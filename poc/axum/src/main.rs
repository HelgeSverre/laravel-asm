use axum::{http::header, routing::get, Router};

async fn json() -> ([(header::HeaderName, &'static str); 1], &'static str) {
    (
        [(header::CONTENT_TYPE, "application/json")],
        r#"{"message":"Hello, Artisan","framework":"laravel-asm"}"#,
    )
}

#[tokio::main]
async fn main() {
    let app = Router::new().route("/json", get(json));
    let listener = tokio::net::TcpListener::bind("0.0.0.0:8083").await.unwrap();
    axum::serve(listener, app).await.unwrap();
}
