'use client';

import { Loader2, Play } from 'lucide-react';
import { useRouter } from 'next/navigation';
import { useCallback, useEffect, useRef, useState } from 'react';
import type { CheckState } from '@/lib/types';

function lastLine(tail: string[]): string {
  const line = [...tail].reverse().find((l) => l.startsWith('drift: ')) ?? '';
  return line.replace(/^drift: /, '');
}

export function CheckControl() {
  const router = useRouter();
  const [state, setState] = useState<CheckState>({ running: false, tail: [] });
  const [error, setError] = useState('');
  const wasRunning = useRef(false);

  const poll = useCallback(async () => {
    const res = await fetch('/api/check', { cache: 'no-store' });
    if (!res.ok) return;
    const next: CheckState = await res.json();
    setState(next);
    if (wasRunning.current && !next.running) router.refresh();
    wasRunning.current = next.running;
  }, [router]);

  useEffect(() => {
    poll();
  }, [poll]);

  useEffect(() => {
    if (!state.running) return;
    const id = setInterval(poll, 1500);
    return () => clearInterval(id);
  }, [state.running, poll]);

  async function start() {
    setError('');
    const res = await fetch('/api/check', { method: 'POST', headers: { 'x-drift': '1' } });
    const body = await res.json();
    if (!res.ok) {
      setError(body.error ?? 'Could not start the check');
      return;
    }
    wasRunning.current = true;
    setState(body);
  }

  // "Run again" buttons elsewhere on the page ask this control to start a check.
  useEffect(() => {
    const onRun = () => {
      if (!wasRunning.current) start();
    };
    window.addEventListener('drift:run', onRun);
    return () => window.removeEventListener('drift:run', onRun);
  });

  const phase = lastLine(state.tail);

  return (
    <>
      {state.running && (
        <div className="fixed inset-x-0 top-0 z-50 h-0.5 overflow-hidden bg-accent-soft" role="progressbar" aria-label="Check running">
          <div className="h-full w-2/5 bg-accent" style={{ animation: 'drift-indeterminate 1.4s ease-in-out infinite' }} />
        </div>
      )}
      <div className="flex min-w-0 items-center gap-3">
        {(state.running || error) && (
          <span className={`hidden min-w-0 truncate text-[13px] sm:block ${error ? 'text-bad' : 'text-ink-2'}`} aria-live="polite">
            {error || phase || 'Starting…'}
          </span>
        )}
        <button
          type="button"
          onClick={start}
          disabled={state.running}
          className="inline-flex h-8 shrink-0 items-center gap-1.5 rounded-lg bg-accent px-3 text-[13px] font-medium text-accent-ink shadow-1 hover:brightness-110 disabled:cursor-default disabled:opacity-70"
        >
          {state.running ? <Loader2 className="size-3.5 animate-spin" /> : <Play className="size-3.5 fill-current" />}
          {state.running ? 'Checking' : 'Run check'}
        </button>
      </div>
    </>
  );
}
