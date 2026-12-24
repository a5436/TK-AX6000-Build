use std::{convert::Infallible, io, net::Ipv4Addr, time::Duration};

use axum::{
    response::sse::{Event, KeepAlive, Sse},
    routing::get,
    Router,
};

async fn snapshot() -> impl axum::response::IntoResponse {
    match crate::read_deployment_limit() {
        Ok(limit) => (
            axum::http::StatusCode::OK,
            [(axum::http::header::CONTENT_TYPE, "application/json")],
            format!(r#"{{"deploymentLimit":{limit}}}"#),
        ),
        Err(_) => (
            axum::http::StatusCode::SERVICE_UNAVAILABLE,
            [(axum::http::header::CONTENT_TYPE, "application/json")],
            "{}".to_owned(),
        ),
    }
}

async fn status_events() -> impl axum::response::IntoResponse {
    let updates = async_stream::stream! {
        let mut timer = tokio::time::interval(Duration::from_secs(2));
        timer.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
        loop {
            timer.tick().await;
            let event = match crate::read_deployment_limit() {
                Ok(limit) => Event::default()
                    .event("status")
                    .data(format!(r#"{{"deploymentLimit":{limit}}}"#)),
                Err(_) => Event::default()
                    .event("unavailable")
                    .data("{}"),
            };
            yield Ok::<_, Infallible>(event);
        }
    };
    Sse::new(updates).keep_alive(KeepAlive::default())
}

#[tokio::main(flavor = "current_thread")]
pub async fn run() -> io::Result<()> {
    let listener = tokio::net::TcpListener::bind((Ipv4Addr::LOCALHOST, 17626)).await?;
    let app = Router::new()
        .route("/health", get(|| async { "ok" }))
        .route("/api/status", get(snapshot))
        .route("/api/status/events", get(status_events));
    axum::serve(listener, app).await
}
