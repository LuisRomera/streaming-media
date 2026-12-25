//! Server-sent event bus used for live scan / file operation progress.
use serde::Serialize;
use tokio::sync::broadcast;

#[derive(Debug, Clone, Serialize)]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum Event {
    /// Progress of a library job. `status`: running | done | error | cancelled.
    Job(JobState),
    /// Library contents changed: clients should refetch.
    LibraryChanged { library_id: i64 },
    /// Background music metadata enrichment.
    Enrich { remaining: i64, current: String },
    /// Long-running file manager operation.
    FileOp {
        id: String,
        op: String,
        status: String,
        name: String,
        done_bytes: u64,
        message: Option<String>,
    },
}

#[derive(Debug, Clone, Serialize)]
pub struct JobState {
    pub library_id: i64,
    pub phase: String,
    pub status: String,
    pub done: u64,
    pub total: u64,
    pub errors: u64,
    pub current: String,
    pub message: Option<String>,
}

#[derive(Clone)]
pub struct Events(broadcast::Sender<Event>);

impl Default for Events {
    fn default() -> Self {
        Self(broadcast::channel(512).0)
    }
}

impl Events {
    pub fn send(&self, event: Event) {
        // An error only means nobody is listening.
        let _ = self.0.send(event);
    }
    pub fn subscribe(&self) -> broadcast::Receiver<Event> {
        self.0.subscribe()
    }
}
