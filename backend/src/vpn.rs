//! Tailscale, through its own program. What needs a permission or an account is asked there.
use crate::os;
use anyhow::{bail, Context, Result};
use serde::{Deserialize, Serialize};
use std::{collections::HashMap, io::ErrorKind, process::Stdio, time::Duration};

#[derive(Debug, Default, PartialEq, Serialize)]
pub struct Vpn {
    pub installed: bool,
    pub signed_in: bool,
    pub connected: bool,
    /// Computers that can take all the traffic to the Internet.
    pub nodes: Vec<Node>,
}

#[derive(Debug, PartialEq, Serialize)]
pub struct Node {
    /// As Tailscale shows it. Its application for Android wants it exactly like this.
    pub name: String,
    pub online: bool,
    pub in_use: bool,
    #[serde(skip)]
    ip: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase")]
struct Status {
    backend_state: String,
    #[serde(rename = "MagicDNSSuffix", default)]
    suffix: String,
    peer: Option<HashMap<String, Peer>>,
}

#[derive(Deserialize)]
#[serde(rename_all = "PascalCase", default)]
#[derive(Default)]
struct Peer {
    #[serde(rename = "DNSName")]
    dns_name: String,
    host_name: String,
    #[serde(rename = "TailscaleIPs")]
    ips: Option<Vec<String>>,
    online: bool,
    exit_node: bool,
    exit_node_option: bool,
}

pub async fn state() -> Result<Vpn> {
    Ok(match run(&["status", "--json"], 6).await? {
        Some(text) => read(&text)?,
        None => Vpn::default(),
    })
}

fn read(text: &str) -> Result<Vpn> {
    let s: Status = serde_json::from_str(text).context("Tailscale answered something unknown")?;
    let end = format!(".{}", s.suffix);
    let mut nodes: Vec<Node> = s
        .peer
        .unwrap_or_default()
        .into_values()
        .filter(|p| p.exit_node_option)
        .filter_map(|p| {
            let whole = p.dns_name.trim_end_matches('.');
            let name = match whole {
                "" => &p.host_name,
                _ => whole.strip_suffix(&end).unwrap_or(whole),
            };
            Some(Node {
                name: name.into(),
                online: p.online,
                in_use: p.exit_node,
                ip: p.ips?.into_iter().next()?,
            })
        })
        .collect();
    nodes.sort_by(|a, b| b.online.cmp(&a.online).then_with(|| a.name.cmp(&b.name)));
    Ok(Vpn {
        installed: true,
        signed_in: !matches!(s.backend_state.as_str(), "NeedsLogin" | "NoState"),
        connected: s.backend_state == "Running",
        nodes,
    })
}

pub async fn connect(on: bool) -> Result<()> {
    if on && !state().await?.signed_in {
        bail!("Open Tailscale and sign in first");
    }
    // Without anything else, "up" keeps all that was chosen before.
    order(&[if on { "up" } else { "down" }]).await
}

/// `None` to go out to the Internet directly.
pub async fn use_exit_node(name: Option<&str>) -> Result<()> {
    let ip = match name {
        None => String::new(),
        Some(name) => {
            let nodes = state().await?.nodes;
            let node = nodes.into_iter().find(|n| n.name == name);
            node.context("That exit node isn't there any more")?.ip
        }
    };
    // Without the second one, the devices of the same house can't be reached.
    let node = format!("--exit-node={ip}");
    order(&["set", &node, "--exit-node-allow-lan-access=true"]).await
}

async fn order(args: &[&str]) -> Result<()> {
    let done = run(args, 20).await?;
    done.map(drop).context("Tailscale isn't installed here")
}

/// What it writes, or nothing if it isn't installed.
async fn run(args: &[&str], seconds: u64) -> Result<Option<String>> {
    let programs: &[&str] = if cfg!(windows) {
        &["tailscale", r"C:\Program Files\Tailscale\tailscale.exe"]
    } else if cfg!(target_os = "macos") {
        &[
            "tailscale",
            "/Applications/Tailscale.app/Contents/MacOS/Tailscale",
        ]
    } else {
        &["tailscale"]
    };
    for program in programs {
        let mut command = tokio::process::Command::from(os::command(program));
        command
            .args(args)
            // In a Mac the application and this are the same program.
            .env("TAILSCALE_BE_CLI", "1")
            .stdin(Stdio::null())
            .kill_on_drop(true);
        let done = tokio::time::timeout(Duration::from_secs(seconds), command.output());
        let out = match done.await.context("Tailscale doesn't answer")? {
            Err(e) if e.kind() == ErrorKind::NotFound => continue,
            out => out.context("Tailscale can't be started")?,
        };
        if !out.status.success() {
            let why = String::from_utf8_lossy(&out.stderr);
            let why: String = why.trim().chars().take(400).collect();
            bail!("Tailscale: {why}");
        }
        return Ok(Some(String::from_utf8_lossy(&out.stdout).into_owned()));
    }
    Ok(None)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_the_exit_nodes() {
        let vpn = read(
            r#"{"BackendState":"Running","MagicDNSSuffix":"tail1.ts.net","Peer":{
            "a":{"DNSName":"nas-1.tail1.ts.net.","HostName":"nas","TailscaleIPs":["100.64.0.2","fd7a::2"],"Online":false,"ExitNode":false,"ExitNodeOption":true},
            "b":{"DNSName":"us-1.mullvad.ts.net.","HostName":"us-1","TailscaleIPs":["100.64.0.3"],"Online":true,"ExitNode":true,"ExitNodeOption":true},
            "c":{"DNSName":"phone.tail1.ts.net.","HostName":"phone","TailscaleIPs":["100.64.0.4"],"Online":true,"ExitNodeOption":false}}}"#,
        )
        .unwrap();
        assert!(vpn.installed && vpn.signed_in && vpn.connected);
        let nodes: Vec<_> = vpn
            .nodes
            .iter()
            .map(|n| (n.name.as_str(), n.online, n.in_use, n.ip.as_str()))
            .collect();
        assert_eq!(
            nodes,
            [
                ("us-1.mullvad.ts.net", true, true, "100.64.0.3"),
                ("nas-1", false, false, "100.64.0.2")
            ]
        );
        let out = read(r#"{"BackendState":"NeedsLogin","MagicDNSSuffix":"","Peer":null}"#).unwrap();
        assert!(!out.signed_in && !out.connected && out.nodes.is_empty());
    }
}
