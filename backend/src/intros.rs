//! Finds the opening of the episodes: the stretch of sound that repeats in others of the
//! same season. Works in the background, one season at a time.
use crate::state::AppState;
use anyhow::{Context, Result};
use std::{collections::HashMap, path::Path, time::Duration};

const RATE: usize = 5000;
const WINDOW: usize = 2048;
const HOP: usize = 256;
/// Hops between the two moments compared by each bit.
const STEP: usize = 4;
const BANDS: usize = 33;
/// Openings are near the beginning.
const SEARCH_MS: i64 = 600_000;
const SHORTEST_MS: i64 = 15_000;
const LONGEST_MS: i64 = 150_000;
/// Episodes each one is compared with, at most.
const TRIES: usize = 4;

/// How the sound changes every 51 ms: one bit for each pair of neighbouring frequency bands.
/// `None` when there is silence. It hardly changes with the format or the volume.
type Print = Vec<Option<u32>>;

fn ms(hops: usize) -> i64 {
    (hops * HOP * 1000 / RATE) as i64
}

/// Power of each frequency; `re` holds one window of samples.
fn spectrum(re: &mut [f32], im: &mut [f32], twiddles: &[(f32, f32)]) {
    let n = re.len();
    im.fill(0.0);
    let bits = n.trailing_zeros();
    for i in 0..n {
        let j = i.reverse_bits() >> (usize::BITS - bits);
        if i < j {
            re.swap(i, j);
        }
    }
    let mut size = 2;
    while size <= n {
        let (half, stride) = (size / 2, n / size);
        for start in (0..n).step_by(size) {
            for k in 0..half {
                let (c, s) = twiddles[k * stride];
                let (a, b) = (start + k, start + k + half);
                let (x, y) = (re[b] * c - im[b] * s, re[b] * s + im[b] * c);
                (re[b], im[b]) = (re[a] - x, im[a] - y);
                re[a] += x;
                im[a] += y;
            }
        }
        size *= 2;
    }
    for (r, i) in re.iter_mut().zip(im) {
        *r = *r * *r + *i * *i;
    }
}

fn fingerprint(samples: &[i16]) -> Print {
    if samples.len() < WINDOW {
        return vec![];
    }
    let turn = std::f32::consts::TAU / WINDOW as f32;
    let twiddles: Vec<_> = (0..WINDOW / 2)
        .map(|k| {
            let a = -turn * k as f32;
            (a.cos(), a.sin())
        })
        .collect();
    let hann: Vec<f32> = (0..WINDOW)
        .map(|i| 0.5 - 0.5 * (turn * i as f32).cos())
        .collect();
    // From 300 to 2000 Hz, where speech and music are, each band wider than the previous.
    let edges: Vec<usize> = (0..=BANDS)
        .map(|b| {
            let hz = 300.0 * (2000.0f32 / 300.0).powf(b as f32 / BANDS as f32);
            (hz * WINDOW as f32 / RATE as f32).round() as usize
        })
        .collect();
    let (mut re, mut im) = (vec![0.0; WINDOW], vec![0.0; WINDOW]);
    let energies: Vec<Option<[f32; BANDS]>> = samples
        .windows(WINDOW)
        .step_by(HOP)
        .map(|w| {
            let loudness = w.iter().map(|&s| (s as f32).powi(2)).sum::<f32>() / WINDOW as f32;
            if loudness < 400.0 {
                return None;
            }
            for ((r, &s), h) in re.iter_mut().zip(w).zip(&hann) {
                *r = s as f32 * h;
            }
            spectrum(&mut re, &mut im, &twiddles);
            let mut bands = [0.0; BANDS];
            for (b, e) in bands.iter_mut().zip(edges.windows(2)) {
                *b = re[e[0]..e[1]].iter().sum();
            }
            Some(bands)
        })
        .collect();
    energies
        .iter()
        .zip(energies.iter().skip(STEP))
        .map(|(before, now)| {
            let (Some(p), Some(n)) = (before, now) else {
                return None;
            };
            Some((0..BANDS - 1).fold(0, |bits, m| {
                bits << 1 | u32::from((n[m] - n[m + 1]) - (p[m] - p[m + 1]) > 0.0)
            }))
        })
        .collect()
}

/// The longest stretch that is the same in both, as start and end in each, in milliseconds.
fn shared(a: &Print, b: &Print) -> Option<((i64, i64), (i64, i64))> {
    // Unrelated sound has half of the bits different; the same one, clearly fewer.
    const LIMIT: i32 = 11;
    let (mut best, mut found) = (0, None);
    for shift in 1 - (b.len() as isize)..a.len() as isize {
        let (i0, j0) = (shift.max(0) as usize, (-shift).max(0) as usize);
        let (mut sum, mut start) = (0, 0);
        for (n, (x, y)) in a[i0..].iter().zip(&b[j0..]).enumerate() {
            sum += match (x, y) {
                (Some(x), Some(y)) => LIMIT - (x ^ y).count_ones() as i32,
                (None, None) => 0,
                _ => -LIMIT,
            };
            if sum <= 0 {
                (sum, start) = (0, n + 1);
            } else if sum > best {
                best = sum;
                found = Some((i0 + start, j0 + start, n + 1 - start));
            }
        }
    }
    let (i, j, len) = found?;
    // Longer than an opening: two copies of the same episode.
    (SHORTEST_MS..=LONGEST_MS)
        .contains(&ms(len))
        .then(|| ((ms(i), ms(i + len)), (ms(j), ms(j + len))))
}

async fn print(app: &AppState, path: &Path, duration_ms: i64) -> Result<Print> {
    let length = (duration_ms * 2 / 5).min(SEARCH_MS);
    let _permit = app.cpu.acquire().await?;
    let out = crate::media_processing::ffmpeg::run(
        tokio::process::Command::new(&app.cfg.ffmpeg)
            .args(["-v", "error", "-nostdin", "-threads", "1", "-t"])
            .arg(format!("{:.3}", length as f64 / 1000.0))
            .arg("-i")
            .arg(path)
            .args(["-map", "0:a:0", "-ac", "1", "-ar"])
            .arg(RATE.to_string())
            .args(["-f", "s16le", "-"]),
        Duration::from_secs(600),
    )
    .await
    .context("reading the sound")?;
    Ok(tokio::task::spawn_blocking(move || {
        let samples: Vec<i16> = out
            .stdout
            .as_chunks::<2>()
            .0
            .iter()
            .map(|b| i16::from_le_bytes(*b))
            .collect();
        fingerprint(&samples)
    })
    .await?)
}

#[derive(sqlx::FromRow)]
struct Episode {
    id: i64,
    path: String,
    duration_ms: i64,
    number: i32,
    done: bool,
    found: bool,
}

pub async fn worker(app: AppState) {
    if !app.cfg.detect_intros || !app.ffmpeg_ok {
        return;
    }
    loop {
        if let Err(e) = pending(&app).await {
            tracing::warn!("looking for openings: {e:#}");
        }
        app.intros.notified().await;
        tokio::time::sleep(Duration::from_secs(5)).await;
    }
}

/// Looks for the opening of the episodes that are new since the last time.
pub async fn pending(app: &AppState) -> Result<()> {
    // With a single episode there is nothing to compare; it waits for the next one.
    let seasons: Vec<(i64, i32)> = sqlx::query_as(
        "SELECT e.title_id, e.season FROM episodes e JOIN title_files x ON x.episode_id = e.id JOIN files f ON f.id = x.file_id
         WHERE f.scan_status = 'ok' AND f.duration_ms >= 60000 GROUP BY 1, 2
         HAVING count(DISTINCT e.number) > 1 AND bool_or(f.intro_at IS NULL) ORDER BY max(f.added_at) DESC",
    )
    .fetch_all(&app.db)
    .await?;
    for (title, number) in seasons {
        season(app, title, number).await?;
    }
    Ok(())
}

async fn season(app: &AppState, title: i64, season: i32) -> Result<()> {
    let mut episodes: Vec<Episode> = sqlx::query_as(
        "SELECT * FROM (SELECT DISTINCT ON (f.id) f.id, f.path, f.duration_ms, e.number, f.intro_at IS NOT NULL AS done,
            f.intro_end IS NOT NULL AS found
         FROM episodes e JOIN title_files x ON x.episode_id = e.id JOIN files f ON f.id = x.file_id
         WHERE e.title_id = $1 AND e.season = $2 AND f.scan_status = 'ok' AND f.duration_ms >= 60000
         ORDER BY f.id, e.number) x ORDER BY number, id",
    )
    .bind(title)
    .bind(season)
    .fetch_all(&app.db)
    .await?;
    let mut prints: HashMap<i64, Print> = HashMap::new();
    for i in 0..episodes.len() {
        if episodes[i].done {
            continue;
        }
        // Scanning and watching come first.
        while !app.scanner.active().is_empty() || app.hls.busy() {
            tokio::time::sleep(Duration::from_secs(10)).await;
        }
        let mut others: Vec<usize> = (0..episodes.len())
            .filter(|&o| episodes[o].number != episodes[i].number)
            .collect();
        others.sort_by_key(|&o| {
            (
                !episodes[o].found,
                (episodes[o].number - episodes[i].number).abs(),
            )
        });
        let mut available = true;
        for o in others.into_iter().take(TRIES) {
            for e in [&episodes[i], &episodes[o]] {
                if prints.contains_key(&e.id) {
                    continue;
                }
                let Ok(path) = app.roots.existing(&e.path) else {
                    // Another time, when its disk is there.
                    available &= e.id != episodes[i].id;
                    prints.insert(e.id, vec![]);
                    continue;
                };
                let p = print(app, &path, e.duration_ms).await.unwrap_or_else(|x| {
                    tracing::debug!("{}: {x:#}", e.path);
                    vec![]
                });
                prints.insert(e.id, p);
            }
            let (a, b) = (episodes[i].id, episodes[o].id);
            let (pa, pb) = (prints.remove(&a), prints.remove(&b));
            let (Some(pa), Some(pb)) = (pa, pb) else {
                continue;
            };
            let (pa, pb, same) = tokio::task::spawn_blocking(move || {
                let same = shared(&pa, &pb);
                (pa, pb, same)
            })
            .await?;
            prints.insert(a, pa);
            prints.insert(b, pb);
            if let Some((mine, other)) = same {
                save(app, a, Some(mine)).await?;
                (episodes[i].done, episodes[i].found) = (true, true);
                if !episodes[o].found {
                    save(app, b, Some(other)).await?;
                    (episodes[o].done, episodes[o].found) = (true, true);
                }
                break;
            }
        }
        if !episodes[i].done && available {
            save(app, episodes[i].id, None).await?;
            episodes[i].done = true;
        }
    }
    Ok(())
}

async fn save(app: &AppState, id: i64, intro: Option<(i64, i64)>) -> sqlx::Result<()> {
    sqlx::query(
        "UPDATE files SET intro_at = now(), intro_start = $2, intro_end = $3 WHERE id = $1",
    )
    .bind(id)
    .bind(intro.map(|i| i.0 as i32))
    .bind(intro.map(|i| i.1 as i32))
    .execute(&app.db)
    .await?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Notes and noise that depend on the seed, `seconds` long.
    fn sound(seed: u32, seconds: usize) -> Vec<f32> {
        let mut state = seed.wrapping_mul(2_654_435_761) | 1;
        let mut random = move || {
            state ^= state << 13;
            state ^= state >> 17;
            state ^= state << 5;
            state as f32 / u32::MAX as f32
        };
        let mut out = Vec::new();
        while out.len() < seconds * RATE {
            let notes: Vec<f32> = (0..3).map(|_| 300.0 * 6f32.powf(random())).collect();
            for i in 0..RATE / 4 {
                let t = i as f32 / RATE as f32;
                let tone: f32 = notes
                    .iter()
                    .map(|n| (std::f32::consts::TAU * n * t).sin())
                    .sum();
                out.push(tone * 2500.0 + (random() - 0.5) * 3000.0);
            }
        }
        out
    }

    fn episode(seed: u32, before: usize, intro: &[f32], gain: f32) -> Print {
        // Not aligned with the windows, at another volume and with noise of its own.
        let own = sound(seed + 100, 200);
        let mut all = sound(seed, before);
        all.extend(&own[..77 * seed as usize % HOP]);
        all.extend(intro);
        all.extend(sound(seed + 50, 60));
        let samples: Vec<i16> = all
            .iter()
            .zip(own.iter().cycle())
            .map(|(s, n)| (s * gain + n * 0.1) as i16)
            .collect();
        fingerprint(&samples)
    }

    #[test]
    fn finds_what_repeats() {
        let intro = sound(7, 30);
        let (a, b) = (episode(1, 12, &intro, 1.0), episode(2, 45, &intro, 0.5));
        let (x, y) = shared(&a, &b).unwrap();
        for ((start, end), expected) in [(x, 12_000), (y, 45_000)] {
            assert!((start - expected).abs() < 1500, "{start}");
            assert!((end - expected - 30_000).abs() < 1500, "{end}");
        }
        // Nothing in common, silence, or the same episode twice.
        assert_eq!(shared(&a, &episode(3, 20, &sound(9, 30), 1.0)), None);
        let silence = fingerprint(&vec![0; RATE * 60]);
        assert_eq!(shared(&silence, &silence), None);
        let long = fingerprint(&sound(4, 200).iter().map(|s| *s as i16).collect::<Vec<_>>());
        assert_eq!(shared(&long, &long), None);
        assert_eq!(shared(&a, &vec![]), None);
    }
}
