import { NextResponse } from 'next/server';
import { getRun } from '@/lib/data';

export const dynamic = 'force-dynamic';

export async function GET(_req: Request, { params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  const run = await getRun(id);
  return run ? NextResponse.json(run) : NextResponse.json({ error: 'Not found' }, { status: 404 });
}
