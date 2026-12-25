use std::{convert::Infallible, io, net::Ipv4Addr, time::Duration};

use axum::{
    extract::State,
    http::{header, StatusCode},
    response::sse::{Event, KeepAlive, Sse},
    routing::get,
    Router,
};
use tokio::sync::watch;

type StatusFeed = watch::Receiver<Option<String>>;

fn read_status(traffic: Option<&serde_json::Value>) -> Option<String> {
    let budget = crate::budget::read().ok()?;
    Some(
        serde_json::json!({
            "deploymentLimit": budget.deployment,
            "detectionLimit": budget.detection,
            "memoryProtection": budget.memory_protection,
            "runtime": crate::runtime_status::snapshot(),
            "traffic": traffic,
        })
        .to_string(),
    )
}

async fn snapshot(State(feed): State<StatusFeed>) -> impl axum::response::IntoResponse {
    let status = feed.borrow().clone();
    let (code, data) = status
        .map(|json| (StatusCode::OK, json))
        .unwrap_or_else(|| (StatusCode::SERVICE_UNAVAILABLE, "{}".into()));
    (code, [(header::CONTENT_TYPE, "application/json")], data)
}

async fn status_events(State(mut feed): State<StatusFeed>) -> impl axum::response::IntoResponse {
    let updates = async_stream::stream! {
        loop {
            let current = feed.borrow_and_update().clone();
            let event = match current {
                Some(json) => Event::default().event("status").data(json),
                None => Event::default().event("unavailable").data("{}"),
            };
            yield Ok::<_, Infallible>(event);
            if feed.changed().await.is_err() {
                break;
            }
        }
    };
    Sse::new(updates).keep_alive(KeepAlive::default())
}

#[tokio::main(flavor = "current_thread")]
pub async fn run() -> io::Result<()> {
    let listener = tokio::net::TcpListener::bind((Ipv4Addr::LOCALHOST, 17626)).await?;
    let (sender, feed) = watch::channel(read_status(None));
    let (traffic_sender, traffic_feed) = watch::channel(None);
    tokio::task::spawn_blocking(move || {
        let mut sampler = crate::traffic::Sampler::new();
        while traffic_sender.send(sampler.sample().ok()).is_ok() {
            std::thread::sleep(Duration::from_secs(5));
        }
    });
    tokio::spawn(async move {
        let mut timer = tokio::time::interval(Duration::from_secs(2));
        timer.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        timer.tick().await;
        loop {
            timer.tick().await;
            if sender
                .send(read_status(traffic_feed.borrow().as_ref()))
                .is_err()
            {
                break;
            }
        }
    });
    let app = Router::new()
        .route("/health", get(|| async { "ok" }))
        .route("/api/status", get(snapshot))
        .route("/api/status/events", get(status_events))
        .with_state(feed);
    axum::serve(listener, app).await
}
