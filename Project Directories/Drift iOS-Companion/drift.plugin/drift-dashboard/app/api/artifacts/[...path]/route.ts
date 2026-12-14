import { NextResponse } from 'next/server';
import { promises as fs } from 'fs';
import path from 'path';
import { insideReports } from '@/lib/data';

export const dynamic = 'force-dynamic';

const MIME: Record<string, string> = {
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.webp': 'image/webp',
  '.md': 'text/markdown; charset=utf-8',
};

export async function GET(_req: Request, { params }: { params: Promise<{ path: string[] }> }) {
  const { path: segments } = await params;
  const file = segments?.length ? insideReports(...segments.map(decodeURIComponent)) : null;
  const type = file ? MIME[path.extname(file).toLowerCase()] : undefined;
  if (!file || !type) return NextResponse.json({ error: 'Not found' }, { status: 404 });
  try {
    const stat = await fs.stat(file);
    if (!stat.isFile()) throw new Error('not a file');
    return new NextResponse(new Uint8Array(await fs.readFile(file)), {
      headers: { 'Content-Type': type, 'Content-Length': String(stat.size), 'Cache-Control': 'private, max-age=3600' },
    });
  } catch {
    return NextResponse.json({ error: 'Not found' }, { status: 404 });
  }
}
