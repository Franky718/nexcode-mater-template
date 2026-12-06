import { NextRequest, NextResponse } from 'next/server';
const ALLOWED_ACTIONS = new Set(['verify_lab', 'sync_demo', 'sim_systolic']);
export async function POST(req: NextRequest) {
  const expectedToken = process.env.NEXCODE_TRIGGER_TOKEN;
  const workerUrl = process.env.NEXCODE_WORKER_URL;
  if (!expectedToken || !workerUrl) {
    return NextResponse.json({ ok: false, error: 'Missing server config' }, { status: 500 });
  }
  const authHeader = req.headers.get('authorization') || '';
  if (authHeader !== `Bearer ${expectedToken}`) {
    return NextResponse.json({ ok: false, error: 'Unauthorized' }, { status: 401 });
  }
  const body = await req.json().catch(() => ({}));
  const action = typeof body?.action === 'string' ? body.action : '';
  if (!ALLOWED_ACTIONS.has(action)) {
    return NextResponse.json({ ok: false, error: 'Invalid action' }, { status: 400 });
  }
  const workerRes = await fetch(`${workerUrl}/execute`, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      Authorization: `Bearer ${expectedToken}`,
    },
    body: JSON.stringify({ action }),
    cache: 'no-store',
  });
  const data = await workerRes.json().catch(() => ({ ok: false }));
  return NextResponse.json(data, { status: workerRes.status });
}
