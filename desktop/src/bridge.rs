//! Lets the devices of this network reach a server that only this computer can, usually through
//! Tailscale: televisions of LG and Samsung can't install it. Everything passes as it comes, so
//! the server still asks for its password.
use anyhow::{bail, Context, Result};
use std::{net::SocketAddr, sync::Arc, time::Duration};
use tauri::async_runtime::{block_on, spawn, JoinHandle};
use tokio::{
    io::copy_bidirectional,
    net::{TcpListener, TcpStream},
    sync::Semaphore,
    task::JoinSet,
    time::{sleep, timeout},
};
use url::Url;

/// Works until it is dropped.
pub struct Bridge {
    pub port: u16,
    task: JoinHandle<()>,
}

impl Bridge {
    pub fn start(server: &Url, port: u16) -> Result<Self> {
        if server.scheme() != "http" {
            bail!("A server with https can be opened directly from any device, without sharing it");
        }
        let host = server.host_str().context("no server")?;
        // Without the brackets of IPv6.
        let host = host.trim_matches(['[', ']']).to_string();
        let to = (host, server.port_or_known_default().unwrap_or(80));
        let listener = block_on(TcpListener::bind(SocketAddr::from(([0, 0, 0, 0], port))))
            .with_context(|| format!("The port {port} is being used by another program"))?;
        let port = listener.local_addr()?.port();
        Ok(Self {
            port,
            task: spawn(pass(listener, Arc::new(to))),
        })
    }
}

impl Drop for Bridge {
    fn drop(&mut self) {
        self.task.abort();
    }
}

async fn pass(listener: TcpListener, to: Arc<(String, u16)>) {
    let room = Arc::new(Semaphore::new(256));
    // They end with this.
    let mut open = JoinSet::new();
    loop {
        while open.try_join_next().is_some() {}
        let Ok(place) = room.clone().acquire_owned().await else {
            return;
        };
        let mut near = match listener.accept().await {
            Ok((near, _)) => near,
            Err(e) => {
                tracing::warn!("sharing: {e}");
                sleep(Duration::from_millis(300)).await;
                continue;
            }
        };
        let to = to.clone();
        open.spawn(async move {
            let _place = place;
            let far = TcpStream::connect((to.0.as_str(), to.1));
            if let Ok(Ok(mut far)) = timeout(Duration::from_secs(10), far).await {
                let _ = (near.set_nodelay(true), far.set_nodelay(true));
                let _ = copy_bidirectional(&mut near, &mut far).await;
            }
        });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{
        io::{Read, Write},
        net,
    };

    #[test]
    fn passes_everything_until_it_stops() {
        let server = net::TcpListener::bind("127.0.0.1:0").unwrap();
        let url = format!("http://{}/", server.local_addr().unwrap());
        std::thread::spawn(move || {
            for mut c in server.incoming().flatten() {
                std::thread::spawn(move || {
                    let mut text = [0; 4];
                    c.read_exact(&mut text).unwrap();
                    c.write_all(&text).unwrap();
                    let _ = c.read(&mut text);
                });
            }
        });
        let bridge = Bridge::start(&Url::parse(&url).unwrap(), 0).unwrap();
        let near = ("127.0.0.1", bridge.port);
        let mut c = net::TcpStream::connect(near).unwrap();
        c.set_read_timeout(Some(Duration::from_secs(5))).unwrap();
        c.write_all(b"hola").unwrap();
        let mut text = [0; 4];
        c.read_exact(&mut text).unwrap();
        assert_eq!(&text, b"hola");

        drop(bridge);
        // What was open is closed too.
        assert!(matches!(c.read(&mut text), Ok(0) | Err(_)));
        std::thread::sleep(Duration::from_millis(100));
        assert!(net::TcpStream::connect(near).is_err());
        assert!(Bridge::start(&Url::parse("https://a.b/").unwrap(), 0).is_err());
    }
}
