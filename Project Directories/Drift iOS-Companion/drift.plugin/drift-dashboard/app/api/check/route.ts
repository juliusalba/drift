import { NextResponse } from 'next/server';
import { checkState, startCheck } from '@/lib/check';

export const dynamic = 'force-dynamic';

export async function GET() {
  return NextResponse.json(await checkState());
}

export async function POST(req: Request) {
  // A custom header forces a CORS preflight, which this route never answers,
  // so a page on another origin can't start a check on this machine.
  if (req.headers.get('x-drift') !== '1') {
    return NextResponse.json({ error: 'Forbidden' }, { status: 403 });
  }
  try {
    return NextResponse.json(await startCheck());
  } catch (error) {
    return NextResponse.json({ error: (error as Error).message }, { status: 500 });
  }
}
