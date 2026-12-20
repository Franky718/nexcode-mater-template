from fastapi import FastAPI, Header, HTTPException
import sqlite3, os

DB_PATH = os.getenv("GATEWAY_SQLITE_PATH", "/data/gateway_wal.db")
app = FastAPI(title="nexcode-core-gateway", version="v7")

def get_db():
    conn = sqlite3.connect(DB_PATH, check_same_thread=False)
    conn.execute("PRAGMA journal_mode=WAL;")
    conn.execute("PRAGMA synchronous=NORMAL;")
    return conn

@app.get("/health")
def health():
    conn = get_db()
    mode = conn.execute("PRAGMA journal_mode;").fetchone()[0]
    conn.close()
    return {"status": "ok", "os": "NEXCODE OS", "channel": "v7-core", "sqlite_mode": mode}

@app.post("/v1/events/ingest")
def ingest(payload: dict, x_tenant_id: str = Header(...)):
    if not x_tenant_id.strip():
        raise HTTPException(status_code=400, detail="missing X-Tenant-ID")
    conn = get_db()
    conn.execute("CREATE TABLE IF NOT EXISTS outbox (id INTEGER PRIMARY KEY AUTOINCREMENT, tenant_id TEXT, body TEXT)")
    conn.execute("INSERT INTO outbox (tenant_id, body) VALUES (?, ?)", (x_tenant_id, str(payload)))
    conn.commit()
    conn.close()
    return {"queued": True, "tenant_id": x_tenant_id}
