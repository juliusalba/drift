import clsx from 'clsx';
import { Check, ChevronLeft, ChevronRight, Copy, ExternalLink, X } from 'lucide-react';
import { useEffect, useRef, useState } from 'react';
import type { Run, Screen } from '@/lib/types';
import { Chip, Dot, errorCounts } from './bits';

type Tab = 'console' | 'network' | 'problems';

export function fixPrompt(run: Run, s: Screen): string {
  const lines = [`Drift found problems on ${s.route || s.name} in ${run.project} (check ${run.id}).`, ''];
  const errors = s.console.filter((c) => c.type === 'pageerror' || c.level === 'error' || c.level === 'warning');
  if (errors.length) {
    lines.push('Console:');
    errors.forEach((c) => lines.push(`- [${c.type === 'pageerror' ? 'uncaught' : c.level}] ${c.text}`));
    lines.push('');
  }
  if (s.network.length) {
    lines.push('Failed requests:');
    s.network.forEach((n) => lines.push(`- ${n.status ?? n.failure ?? 'failed'} ${n.method ?? 'GET'} ${n.url}`));
    lines.push('');
  }
  if (s.problems.length) {
    lines.push('Problems:');
    s.problems.forEach((p) => lines.push(`- ${p.severity} ${p.title}${p.file ? ` (${p.file}${p.line ? `:${p.line}` : ''})` : ''}${p.recommendation ? `. ${p.recommendation}` : ''}`));
    lines.push('');
  }
  if (s.screenshotFile) lines.push(`Screenshot: ${s.screenshotFile}`, '');
  lines.push('Find the code that renders this screen, fix the cause of each item, then run /drift:check to confirm it is clean.');
  return lines.join('\n');
}

function Empty({ children }: { children: React.ReactNode }) {
  return <p className="px-4 py-6 text-center text-[13px] text-ink-3">{children}</p>;
}

export function ScreenDrawer({
  run,
  index,
  onClose,
  onMove,
}: {
  run: Run;
  index: number;
  onClose: () => void;
  onMove: (delta: number) => void;
}) {
  const screen = run.screens[index];
  const counts = errorCounts(screen);
  const firstTab: Tab = counts.problems ? 'problems' : counts.consoleErrors || counts.warnings ? 'console' : counts.network ? 'network' : 'console';
  const [tab, setTab] = useState<Tab>(firstTab);
  const [copied, setCopied] = useState(false);
  const closeRef = useRef<HTMLButtonElement>(null);

  useEffect(() => {
    setTab(firstTab);
    setCopied(false);
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [index]);

  useEffect(() => {
    closeRef.current?.focus();
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') onClose();
      if (e.key === 'ArrowRight' || e.key === 'j') onMove(1);
      if (e.key === 'ArrowLeft' || e.key === 'k') onMove(-1);
    };
    window.addEventListener('keydown', onKey);
    const prev = document.body.style.overflow;
    document.body.style.overflow = 'hidden';
    return () => {
      window.removeEventListener('keydown', onKey);
      document.body.style.overflow = prev;
    };
  }, [onClose, onMove]);

  async function copy() {
    await navigator.clipboard.writeText(fixPrompt(run, screen));
    setCopied(true);
    setTimeout(() => setCopied(false), 1800);
  }

  const tabs: { id: Tab; label: string; n: number }[] = [
    { id: 'console', label: 'Console', n: screen.console.length },
    { id: 'network', label: 'Network', n: screen.network.length },
    { id: 'problems', label: 'Problems', n: screen.problems.length },
  ];
  const hasIssues = screen.status !== 'pass';

  return (
    <div className="fixed inset-0 z-40 flex justify-end" role="dialog" aria-modal="true" aria-label={`${screen.name} details`}>
      <button type="button" aria-label="Close" onClick={onClose} className="absolute inset-0 bg-black/30 dark:bg-black/50" style={{ animation: 'drift-fade 160ms ease-out' }} />
      <div
        className="relative flex h-full w-full flex-col bg-surface shadow-3 sm:w-[min(760px,92vw)] sm:rounded-l-2xl"
        style={{ animation: 'drift-sheet-in 220ms cubic-bezier(.2,.8,.2,1)' }}
      >
        <header className="flex items-center gap-3 border-b border-line px-4 py-3 sm:px-5">
          <Dot status={screen.status} />
          <div className="min-w-0 flex-1">
            <h2 className="truncate font-mono text-[14px] font-medium">{screen.route || screen.name}</h2>
            <p className="text-[12px] text-ink-3">
              Screen {index + 1} of {run.screens.length}
            </p>
          </div>
          <div className="flex items-center gap-0.5">
            <button type="button" onClick={() => onMove(-1)} aria-label="Previous screen" className="grid size-8 place-items-center rounded-lg text-ink-2 hover:bg-sunken">
              <ChevronLeft className="size-4" />
            </button>
            <button type="button" onClick={() => onMove(1)} aria-label="Next screen" className="grid size-8 place-items-center rounded-lg text-ink-2 hover:bg-sunken">
              <ChevronRight className="size-4" />
            </button>
            <button ref={closeRef} type="button" onClick={onClose} aria-label="Close" className="grid size-8 place-items-center rounded-lg text-ink-2 hover:bg-sunken">
              <X className="size-4" />
            </button>
          </div>
        </header>

        <div className="min-h-0 flex-1 overflow-y-auto">
          <div className="bg-sunken p-4 sm:p-5">
            {screen.screenshot ? (
              // Capped so the error tabs stay in view; the capture scrolls inside its own frame.
              <div
                className={clsx(
                  'mx-auto max-h-[46vh] overflow-y-auto overscroll-contain rounded-xl bg-surface shadow-2',
                  run.platform === 'ios' ? 'max-w-[240px] rounded-[28px]' : '',
                )}
              >
                {/* eslint-disable-next-line @next/next/no-img-element */}
                <img src={screen.screenshot} alt={`Capture of ${screen.route || screen.name}`} className="block w-full" />
              </div>
            ) : (
              <Empty>No capture for this screen.</Empty>
            )}
          </div>

          <div className="sticky top-0 z-10 flex gap-1 border-b border-line bg-surface px-4 pt-2 sm:px-5" role="tablist">
            {tabs.map((t) => (
              <button
                key={t.id}
                type="button"
                role="tab"
                aria-selected={tab === t.id}
                onClick={() => setTab(t.id)}
                className={clsx(
                  '-mb-px flex items-center gap-1.5 border-b-2 px-2 pb-2 text-[13px] font-medium',
                  tab === t.id ? 'border-ink text-ink' : 'border-transparent text-ink-3 hover:text-ink-2',
                )}
              >
                {t.label}
                <span className="tabular-nums text-ink-3">{t.n}</span>
              </button>
            ))}
          </div>

          <div className="px-4 py-3 sm:px-5" role="tabpanel">
            {tab === 'console' &&
              (screen.console.length ? (
                <ul className="divide-y divide-line">
                  {screen.console.map((c, i) => (
                    <li key={i} className="flex gap-3 py-2.5">
                      <Chip tone={c.level === 'warning' ? 'warn' : 'bad'}>{c.type === 'pageerror' ? 'uncaught' : c.level ?? 'log'}</Chip>
                      <code className="min-w-0 flex-1 whitespace-pre-wrap break-words font-mono text-[12.5px] leading-5">{c.text}</code>
                    </li>
                  ))}
                </ul>
              ) : (
                <Empty>No console errors or warnings on this screen.</Empty>
              ))}
            {tab === 'network' &&
              (screen.network.length ? (
                <ul className="divide-y divide-line">
                  {screen.network.map((n, i) => (
                    <li key={i} className="flex items-baseline gap-3 py-2.5">
                      <Chip tone="bad">{n.status ?? 'failed'}</Chip>
                      <span className="font-mono text-[12px] text-ink-3">{n.method ?? 'GET'}</span>
                      <code className="min-w-0 flex-1 break-all font-mono text-[12.5px] leading-5">{n.url}</code>
                    </li>
                  ))}
                </ul>
              ) : (
                <Empty>Every request on this screen succeeded.</Empty>
              ))}
            {tab === 'problems' &&
              (screen.problems.length ? (
                <ul className="divide-y divide-line">
                  {screen.problems.map((p, i) => (
                    <li key={i} className="space-y-1 py-3">
                      <div className="flex items-start gap-2">
                        <Chip tone={p.severity === 'P0' || p.severity === 'P1' ? 'bad' : 'warn'}>{p.severity}</Chip>
                        <p className="font-medium">{p.title}</p>
                      </div>
                      {p.expected && <p className="text-[13px] text-ink-2">Expected: {p.expected}</p>}
                      {p.recommendation && <p className="text-[13px] text-ink-2">{p.recommendation}</p>}
                      {p.file && (
                        <p className="font-mono text-[12px] text-ink-3">
                          {p.file}
                          {p.line ? `:${p.line}` : ''}
                        </p>
                      )}
                    </li>
                  ))}
                </ul>
              ) : (
                <Empty>No walkthrough findings on this screen.</Empty>
              ))}
          </div>
        </div>

        <footer className="flex items-center gap-2 border-t border-line px-4 py-3 sm:px-5">
          {screen.screenshot && (
            <a href={screen.screenshot} target="_blank" rel="noreferrer" className="inline-flex h-9 items-center gap-1.5 rounded-lg px-3 text-[13px] font-medium text-ink-2 hover:bg-sunken">
              <ExternalLink className="size-3.5" />
              Full image
            </a>
          )}
          <button
            type="button"
            onClick={copy}
            disabled={!hasIssues}
            className="ml-auto inline-flex h-9 items-center gap-1.5 rounded-lg bg-accent px-3.5 text-[13px] font-medium text-accent-ink shadow-1 hover:brightness-110 disabled:bg-sunken disabled:text-ink-3 disabled:shadow-none"
          >
            {copied ? <Check className="size-3.5" /> : <Copy className="size-3.5" />}
            {copied ? 'Copied' : hasIssues ? 'Copy fix prompt' : 'Nothing to fix'}
          </button>
        </footer>
      </div>
    </div>
  );
}
