//! Single-password authentication with server-side sessions.
use super::{ok, JsonResult};
use crate::{
    config::Config,
    db::{self, Db},
    error::{ApiResult, AppError},
    now, os, settings,
    state::AppState,
};
use anyhow::{anyhow, Context, Result};
use argon2::{
    password_hash::{PasswordHash, SaltString},
    Argon2, PasswordHasher, PasswordVerifier,
};
use axum::{
    extract::{ConnectInfo, Path, Request, State},
    http::{header, HeaderMap, StatusCode},
    middleware::Next,
    response::{IntoResponse, Response},
    Json,
};
use chrono::{TimeDelta, Utc};
use rand::{distributions::Alphanumeric, Rng, RngCore};
use serde::Deserialize;
use serde_json::json;
use sha2::{Digest, Sha256};
use std::{
    io::Write,
    net::{IpAddr, SocketAddr},
    sync::Arc,
};

const COOKIE: &str = "sm_session";
const DAYS: i64 = 30;

fn sha(data: &[u8]) -> [u8; 32] {
    Sha256::digest(data).into()
}

/// What a password is checked against.
pub enum Password {
    /// From the environment or the generated file, where it is readable anyway.
    Digest([u8; 32]),
    /// Chosen in the web page and kept in the database.
    Argon2(String),
}

impl Password {
    /// Chosen in the web page, so nobody can read it again.
    pub fn is_chosen(&self) -> bool {
        matches!(self, Self::Argon2(_))
    }

    /// Slow on purpose; runs outside the async threads.
    async fn matches(self: Arc<Self>, candidate: String) -> ApiResult<bool> {
        Ok(tokio::task::spawn_blocking(move || match &*self {
            // Comparing digests: timing reveals nothing useful about the password.
            Self::Digest(d) => sha(candidate.as_bytes()) == *d,
            Self::Argon2(h) => PasswordHash::new(h).is_ok_and(|h| {
                Argon2::default()
                    .verify_password(candidate.as_bytes(), &h)
                    .is_ok()
            }),
        })
        .await?)
    }
}

/// The password saved from the web page, else `AUTH_PASSWORD`, else one generated on first
/// start and kept in `DATA_DIR`.
pub async fn load_password(cfg: &Config, db: &Db) -> Result<Option<Password>> {
    if cfg.auth_disabled {
        tracing::warn!(
            "AUTH_DISABLED is set: anyone who can reach this server can browse, upload and delete files"
        );
        return Ok(None);
    }
    if let Some(hash) = settings::get(db, settings::PASSWORD).await? {
        PasswordHash::new(&hash).map_err(|e| anyhow!("the saved password is damaged: {e}"))?;
        tracing::info!("using the password saved in Settings");
        return Ok(Some(Password::Argon2(hash)));
    }
    if let Some(p) = &cfg.auth_password {
        return Ok(Some(Password::Digest(sha(p.as_bytes()))));
    }
    let file = cfg.data_dir.join("password");
    let password = match std::fs::read_to_string(&file) {
        Ok(p) if !p.trim().is_empty() => p.trim().to_string(),
        _ => {
            let p: String = rand::thread_rng()
                .sample_iter(Alphanumeric)
                .take(16)
                .map(char::from)
                .collect();
            os::private(
                std::fs::OpenOptions::new()
                    .write(true)
                    .create(true)
                    .truncate(true),
            )
            .open(&file)
            .and_then(|mut f| writeln!(f, "{p}"))
            .with_context(|| format!("writing {file:?}"))?;
            p
        }
    };
    tracing::info!("AUTH_PASSWORD is not set. Sign in with the generated password: {password}");
    Ok(Some(Password::Digest(sha(password.as_bytes()))))
}

fn token_hash(headers: &HeaderMap) -> Option<[u8; 32]> {
    headers
        .get_all(header::COOKIE)
        .iter()
        .filter_map(|v| v.to_str().ok())
        .flat_map(|v| v.split(';'))
        .find_map(|c| c.trim().strip_prefix(COOKIE)?.strip_prefix('='))
        .map(|t| sha(t.as_bytes()))
}

async fn signed_in(app: &AppState, headers: &HeaderMap) -> ApiResult<bool> {
    if !app.auth_enabled() {
        return Ok(true);
    }
    let Some(hash) = token_hash(headers) else {
        return Ok(false);
    };
    if app.sessions.contains_key(&hash) {
        return Ok(true);
    }
    let valid: bool = sqlx::query_scalar(concat!(
        "SELECT EXISTS (SELECT 1 FROM sessions WHERE token_hash = $1 AND expires_at > ",
        now!(),
        ")"
    ))
    .bind(&hash[..])
    .fetch_one(&app.db)
    .await?;
    if valid {
        app.sessions.insert(hash, ()).await;
    }
    Ok(valid)
}

pub async fn require(State(app): State<AppState>, req: Request, next: Next) -> Response {
    match signed_in(&app, req.headers()).await {
        Ok(true) => next.run(req).await,
        Ok(false) => AppError::Unauthorized.into_response(),
        Err(e) => e.into_response(),
    }
}

pub async fn me(State(app): State<AppState>, headers: HeaderMap) -> JsonResult {
    Ok(Json(json!({
        "authenticated": signed_in(&app, &headers).await?,
        "auth_enabled": app.auth_enabled(),
    })))
}

/// Checks the password, slowing down who keeps guessing. The caller holds the login lock,
/// so attempts are counted one by one.
async fn verify(app: &AppState, ip: IpAddr, candidate: String, wrong: &str) -> ApiResult<()> {
    let Some(expected) = app.password() else {
        return Ok(());
    };
    let failures = app.login_failures.get(&ip).await.unwrap_or(0);
    if failures >= 10 {
        return Err(AppError::TooMany(
            "Too many attempts. Try again in a few minutes.".into(),
        ));
    }
    if !expected.matches(candidate).await? {
        app.login_failures.insert(ip, failures + 1).await;
        return Err(AppError::Forbidden(wrong.into()));
    }
    app.login_failures.invalidate(&ip).await;
    Ok(())
}

const LOCK: &str = "login";

#[derive(Deserialize)]
pub struct Login {
    password: String,
}

pub async fn login(
    State(app): State<AppState>,
    ConnectInfo(addr): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    Json(body): Json<Login>,
) -> ApiResult<Response> {
    if !app.auth_enabled() {
        return Ok(ok().into_response());
    }
    let _lock = app.lock(LOCK.into()).await;
    verify(&app, addr.ip(), body.password, "Wrong password").await?;

    signed(&app, &headers).await
}

/// Saves a new session and returns what its device has to present.
async fn new_session(app: &AppState, lasts: TimeDelta) -> ApiResult<String> {
    let mut raw = [0u8; 32];
    rand::rngs::OsRng.fill_bytes(&mut raw);
    let token = hex::encode(raw);
    sqlx::query("INSERT INTO sessions (token_hash, expires_at) VALUES ($1, $2)")
        .bind(&sha(token.as_bytes())[..])
        .bind(db::utc(Utc::now() + lasts))
        .execute(&app.db)
        .await?;
    Ok(token)
}

async fn signed(app: &AppState, headers: &HeaderMap) -> ApiResult<Response> {
    let token = new_session(app, TimeDelta::days(DAYS)).await?;
    let secure = headers
        .get("x-forwarded-proto")
        .is_some_and(|v| v.as_bytes() == b"https");
    let cookie = format!(
        "{COOKIE}={token}; Path=/; HttpOnly; SameSite=Lax; Max-Age={}{}",
        DAYS * 86_400,
        if secure { "; Secure" } else { "" }
    );
    Ok(([(header::SET_COOKIE, cookie)], ok()).into_response())
}

/// Address that signs in without the password, once and only for a minute. It is for the desktop
/// application, whose user is the owner of the server that runs inside.
pub async fn ticket(app: &AppState) -> ApiResult<String> {
    if !app.auth_enabled() {
        return Ok("/".into());
    }
    let token = new_session(app, TimeDelta::minutes(1)).await?;
    Ok(format!("/api/auth/enter/{token}"))
}

pub async fn enter(
    State(app): State<AppState>,
    Path(ticket): Path<String>,
    headers: HeaderMap,
) -> ApiResult<Response> {
    let used = sqlx::query(concat!(
        "DELETE FROM sessions WHERE token_hash = $1 AND expires_at > ",
        now!()
    ))
    .bind(&sha(ticket.as_bytes())[..])
    .execute(&app.db)
    .await?;
    let home = [(header::LOCATION, "/")];
    if used.rows_affected() == 0 {
        // The page asks for the password.
        return Ok((StatusCode::SEE_OTHER, home).into_response());
    }
    let cookie = signed(&app, &headers).await?;
    Ok((StatusCode::SEE_OTHER, home, cookie.headers().clone()).into_response())
}

pub async fn logout(State(app): State<AppState>, headers: HeaderMap) -> ApiResult<Response> {
    if let Some(hash) = token_hash(&headers) {
        sqlx::query("DELETE FROM sessions WHERE token_hash = $1")
            .bind(&hash[..])
            .execute(&app.db)
            .await?;
        app.sessions.invalidate(&hash).await;
    }
    let cookie = format!("{COOKIE}=; Path=/; HttpOnly; SameSite=Lax; Max-Age=0");
    Ok(([(header::SET_COOKIE, cookie)], ok()).into_response())
}

#[derive(Deserialize)]
pub struct Change {
    current: String,
    new: String,
}

/// Replaces the password and signs out every other device.
pub async fn change_password(
    State(app): State<AppState>,
    ConnectInfo(addr): ConnectInfo<SocketAddr>,
    headers: HeaderMap,
    Json(body): Json<Change>,
) -> JsonResult {
    if !app.auth_enabled() {
        return Err(AppError::bad("This server doesn't use a password"));
    }
    if body.new.chars().count() < 8 {
        return Err(AppError::bad(
            "The new password needs at least 8 characters",
        ));
    }
    if body.new.len() > 500 {
        return Err(AppError::bad("The new password is too long"));
    }
    let _lock = app.lock(LOCK.into()).await;
    verify(
        &app,
        addr.ip(),
        body.current,
        "The current password is wrong",
    )
    .await?;
    let hash = tokio::task::spawn_blocking(move || {
        let salt = SaltString::generate(&mut rand::rngs::OsRng);
        Argon2::default()
            .hash_password(body.new.as_bytes(), &salt)
            .map(|h| h.to_string())
            .map_err(|e| anyhow!("hashing the password: {e}"))
    })
    .await??;
    let mut tx = app.db.begin().await?;
    settings::save(&mut tx, settings::PASSWORD, &hash).await?;
    let own = token_hash(&headers).unwrap_or_default();
    sqlx::query("DELETE FROM sessions WHERE token_hash <> $1")
        .bind(&own[..])
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    app.set_password(Password::Argon2(hash));
    app.sessions.invalidate_all();
    Ok(ok())
}
