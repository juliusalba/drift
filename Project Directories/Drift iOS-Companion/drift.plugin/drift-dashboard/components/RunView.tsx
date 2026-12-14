'use client';

import clsx from 'clsx';
import { ChevronRight, Copy, FileText, RotateCw } from 'lucide-react';
import { useCallback, useState } from 'react';
import { fullDate, platformLabel, plural, timeAgo } from '@/lib/format';
import type { Run, RunSummary, Screen } from '@/lib/types';
import { Chip, Dot, ScreenChips, ScreenStrip, runWords } from './bits';
import { ScreenDrawer } from './ScreenDrawer';

function Shot({ screen, platform, className }: { screen: Screen; platform: string; className?: string }) {
  // The frame sets the size; the capture is pinned inside it so a tall full-page image can't stretch the card.
  return (
    <span className={clsx('relative block h-full w-full overflow-hidden bg-sunken', className)}>
      {screen.screenshot && (
        // eslint-disable-next-line @next/next/no-img-element
        <img
          src={screen.screenshot}
          alt=""
          loading="lazy"
          className={clsx('absolute inset-0 h-full w-full object-cover', platform === 'ios' ? 'object-top' : 'object-left-top')}
        />
      )}
    </span>
  );
}

/** Findings from the walkthrough that don't belong to a captured screen. */
function looseFindings(run: Run) {
  const names = new Set(run.screens.map((s) => s.name));
  return run.problems.filter((p) => !names.has(p.screen));
}

function headline(run: Run): string {
  const total = run.screens.length;
  const flagged = run.screens.filter((s) => s.status !== 'pass').length;
  const loose = looseFindings(run).length;
  if (total && !flagged && loose) return `${loose === 1 ? '1 finding' : `${loose} findings`} to review across ${total === 1 ? '1 screen' : `${total} screens`}`;
  if (run.status === 'no_evidence' || (!total && run.status !== 'fail')) return 'Nothing was captured';
  if (run.status === 'fail' && !total) return 'The check could not run';
  if (!flagged) return total === 1 ? 'The screen is clean' : `All ${total} screens are clean`;
  return `${flagged} of ${total} screens need attention`;
}

/** Clean share of each recent run as a small bar chart; the run on screen is the solid bar. */
function Trend({ runs, currentId }: { runs: RunSummary[]; currentId: string }) {
  const recent = runs.slice(0, 14).reverse();
  if (recent.length < 2) return null;
  return (
    <div className="hidden shrink-0 items-end gap-1 sm:flex" style={{ height: 44 }} aria-label="Clean screens in recent checks">
      {recent.map((r) => {
        const share = r.screens ? r.clean / r.screens : 0;
        return (
          <span
            key={r.id}
            title={`${timeAgo(r.timestamp)}: ${r.screens ? `${r.clean} of ${r.screens} clean` : 'nothing captured'}`}
            className={clsx('w-2 rounded-sm', r.id === currentId ? 'bg-accent' : r.screens ? 'bg-line-strong' : 'bg-bad-soft')}
            style={{ height: `${Math.max(10, share * 100)}%` }}
          />
        );
      })}
    </div>
  );
}

type Filter = 'all' | 'attention' | 'clean';

export function RunView({ run, isLatest, history = [] }: { run: Run; isLatest: boolean; history?: RunSummary[] }) {
  const [open, setOpen] = useState<number | null>(null);
  const [filter, setFilter] = useState<Filter>('all');
  const [copied, setCopied] = useState(false);
  const flagged = run.screens.map((s, i) => ({ s, i })).filter(({ s }) => s.status !== 'pass');
  const words = runWords[run.status];
  const close = useCallback(() => setOpen(null), []);
  const move = useCallback(
    (delta: number) => setOpen((i) => (i === null ? i : (i + delta + run.screens.length) % run.screens.length)),
    [run.screens.length],
  );
  const reportUrl = run.reportFile ? `/api/artifacts/run-${encodeURIComponent(run.id)}/report.md` : undefined;

  return (
    <div className="min-w-0 space-y-6">
      {/* Run header: what happened, in one line, with the per-screen strip under it. */}
      <section className="rounded-2xl bg-surface p-5 shadow-2 sm:p-6">
        <div className="flex items-start justify-between gap-3">
          <div className="min-w-0">
            <p className={clsx('text-[13px] font-medium', words.tone)}>{isLatest ? `Latest check · ${words.label}` : words.label}</p>
            <h1 className="mt-1 text-[22px] font-semibold leading-tight tracking-tight">{headline(run)}</h1>
            <p className="mt-1.5 flex flex-wrap items-center gap-x-2 text-[13px] text-ink-3">
              <span title={fullDate(run.timestamp)}>{timeAgo(run.timestamp)}</span>
              <span aria-hidden>·</span>
              <span>{platformLabel(run.platform)}</span>
              {run.screens.length > 0 && (
                <>
                  <span aria-hidden>·</span>
                  <span>{plural(run.screens.length, 'screen')}</span>
                </>
              )}
              <span aria-hidden>·</span>
              <span className="font-mono">{run.id}</span>
            </p>
          </div>
          <div className="flex shrink-0 items-start gap-3">
          <Trend runs={history} currentId={run.id} />
          {reportUrl && (
            <a href={reportUrl} target="_blank" rel="noreferrer" aria-label="Open the markdown report" className="inline-flex h-8 shrink-0 items-center gap-1.5 rounded-lg px-2 text-[13px] font-medium text-ink-2 hover:bg-sunken hover:text-ink sm:px-2.5">
              <FileText className="size-4 sm:size-3.5" />
              <span className="hidden sm:inline">Report</span>
            </a>
          )}
          </div>
        </div>
        {run.screens.length > 0 && <ScreenStrip screens={run.screens} className="mt-5" />}

        {(run.status === 'no_evidence' || (run.status === 'fail' && !run.screens.length)) && (
          <div className="mt-5 rounded-xl bg-bad-soft p-4">
            <p className="text-[13px] font-medium text-bad">
              {run.legacy ? 'This check was made by an older Drift that did not save screenshots.' : 'Why nothing was captured'}
            </p>
            {run.failure && <pre className="mt-2 max-h-48 overflow-auto whitespace-pre-wrap break-words font-mono text-[12px] leading-5 text-ink-2">{run.failure}</pre>}
            <div className="mt-3 flex flex-wrap gap-1.5">
              <button
                type="button"
                onClick={() => window.dispatchEvent(new Event('drift:run'))}
                className="inline-flex h-7 items-center gap-1.5 rounded-md bg-surface px-2.5 text-[12.5px] font-medium shadow-1 hover:shadow-2"
              >
                <RotateCw className="size-3.5" />
                Run again
              </button>
              {run.failure && (
                <button
                  type="button"
                  onClick={async () => {
                    await navigator.clipboard.writeText(`Drift could not capture ${run.project} (check ${run.id}):\n${run.failure}\nFind out why and fix it.`);
                    setCopied(true);
                    setTimeout(() => setCopied(false), 1800);
                  }}
                  className="inline-flex h-7 items-center gap-1.5 rounded-md bg-surface px-2.5 text-[12.5px] font-medium shadow-1 hover:shadow-2"
                >
                  <Copy className="size-3.5" />
                  {copied ? 'Copied' : 'Copy error for Claude'}
                </button>
              )}
            </div>
          </div>
        )}
        {run.failure && run.screens.length > 0 && (
          <div className="mt-5 rounded-xl bg-warn-soft p-4">
            <p className="text-[13px] font-medium text-warn">Drift noticed something about this run</p>
            <pre className="mt-2 max-h-40 overflow-auto whitespace-pre-wrap break-words font-mono text-[12px] leading-5 text-ink-2">{run.failure}</pre>
          </div>
        )}
      </section>

      {flagged.length > 0 && (
        <section aria-labelledby="attention-h" className="rounded-2xl bg-sunken p-1.5">
          <h2 id="attention-h" className="flex items-center gap-2 px-2.5 pb-2 pt-1.5 text-[13px] font-medium text-ink-2">
            Needs attention
            <span className="tabular-nums text-ink-3">{flagged.length}</span>
          </h2>
          <ul className="space-y-1">
            {flagged.map(({ s, i }) => (
              <li key={i}>
                <button
                  type="button"
                  onClick={() => setOpen(i)}
                  className="group flex w-full items-center gap-3 rounded-xl bg-surface p-2 text-left shadow-1 hover:shadow-2"
                >
                  <span className={clsx('shrink-0 overflow-hidden rounded-lg bg-sunken', run.platform === 'ios' ? 'h-16 w-9' : 'h-12 w-[76px]')}>
                    <Shot screen={s} platform={run.platform} />
                  </span>
                  <span className="min-w-0 flex-1 space-y-1">
                    <span className="flex items-center gap-2">
                      <Dot status={s.status} />
                      <span className="truncate font-mono text-[13px] font-medium">{s.route || s.name}</span>
                    </span>
                    <ScreenChips screen={s} />
                  </span>
                  <ChevronRight className="size-4 shrink-0 text-ink-3 group-hover:text-ink-2" />
                </button>
              </li>
            ))}
          </ul>
        </section>
      )}

      {looseFindings(run).length > 0 && (
        <section aria-labelledby="findings-h" className="rounded-2xl bg-sunken p-1.5">
          <div className="flex items-center justify-between gap-2 px-2.5 pb-2 pt-1.5">
            <h2 id="findings-h" className="flex items-center gap-2 text-[13px] font-medium text-ink-2">
              Findings
              <span className="tabular-nums text-ink-3">{looseFindings(run).length}</span>
            </h2>
            <button
              type="button"
              onClick={async () => {
                const list = looseFindings(run)
                  .map((p) => `- ${p.severity} ${p.screen ? `[${p.screen}] ` : ''}${p.title}${p.file ? ` (${p.file}${p.line ? `:${p.line}` : ''})` : ''}${p.recommendation ? `. ${p.recommendation}` : ''}`)
                  .join('\n');
                await navigator.clipboard.writeText(`Drift's walkthrough of ${run.project} (check ${run.id}) found:\n${list}\n\nFix each one, then run /drift:check to confirm.`);
                setCopied(true);
                setTimeout(() => setCopied(false), 1800);
              }}
              className="inline-flex h-7 items-center gap-1.5 rounded-md px-2 text-[12.5px] font-medium text-ink-2 hover:bg-surface"
            >
              <Copy className="size-3.5" />
              {copied ? 'Copied' : 'Copy fix prompt'}
            </button>
          </div>
          <ul className="space-y-1">
            {looseFindings(run).map((p, i) => (
              <li key={i} className="rounded-xl bg-surface px-3 py-2.5 shadow-1">
                <div className="flex items-start gap-2">
                  <Chip tone={p.severity === 'P0' || p.severity === 'P1' ? 'bad' : 'warn'}>{p.severity}</Chip>
                  <div className="min-w-0 flex-1">
                    <p className="font-medium leading-5">{p.title}</p>
                    {p.screen && <p className="mt-0.5 text-[12.5px] text-ink-3">{p.screen}</p>}
                    {p.recommendation && <p className="mt-1 text-[13px] text-ink-2">{p.recommendation}</p>}
                  </div>
                </div>
              </li>
            ))}
          </ul>
        </section>
      )}

      {run.screens.length > 0 && (
        <section aria-labelledby="screens-h">
          <div className="mb-3 flex flex-wrap items-center justify-between gap-2 px-1">
            <h2 id="screens-h" className="flex items-center gap-2 text-[13px] font-medium text-ink-2">
              Screens
              <span className="tabular-nums text-ink-3">{run.screens.length}</span>
            </h2>
            {flagged.length > 0 && flagged.length < run.screens.length && (
              <div className="flex rounded-full bg-sunken p-0.5" role="radiogroup" aria-label="Show screens">
                {(
                  [
                    ['all', 'All', run.screens.length],
                    ['attention', 'Needs attention', flagged.length],
                    ['clean', 'Clean', run.screens.length - flagged.length],
                  ] as const
                ).map(([id, label, n]) => (
                  <button
                    key={id}
                    type="button"
                    role="radio"
                    aria-checked={filter === id}
                    onClick={() => setFilter(id)}
                    className={clsx(
                      'h-7 rounded-full px-3 text-[12.5px] font-medium',
                      filter === id ? 'bg-surface text-ink shadow-1' : 'text-ink-3 hover:text-ink-2',
                    )}
                  >
                    {label} <span className="tabular-nums opacity-60">{n}</span>
                  </button>
                ))}
              </div>
            )}
          </div>
          <ul className={clsx('grid gap-4', run.platform === 'ios' ? 'grid-cols-2 sm:grid-cols-3 lg:grid-cols-4' : 'grid-cols-1 sm:grid-cols-2 xl:grid-cols-3')}>
            {run.screens.map((s, i) =>
              (filter === 'attention' && s.status === 'pass') || (filter === 'clean' && s.status !== 'pass') ? null : (
              <li key={i}>
                <button type="button" onClick={() => setOpen(i)} className="group block w-full text-left">
                  <span
                    className={clsx(
                      'block overflow-hidden bg-surface shadow-2 transition-[box-shadow,transform] duration-200 group-hover:-translate-y-0.5 group-hover:shadow-3',
                      run.platform === 'ios' ? 'aspect-[9/19] rounded-[22px] p-1' : 'rounded-xl',
                    )}
                  >
                    {run.platform !== 'ios' && (
                      <span className="flex h-7 items-center gap-2 border-b border-line px-2.5">
                        <Dot status={s.status} />
                        <span className="truncate font-mono text-[11.5px] text-ink-2">{s.route || s.name}</span>
                      </span>
                    )}
                    <span className={clsx('block overflow-hidden', run.platform === 'ios' ? 'h-full rounded-[18px]' : 'aspect-[16/10]')}>
                      <Shot screen={s} platform={run.platform} />
                    </span>
                  </span>
                  {run.platform === 'ios' && (
                    <span className="mt-2 flex items-center gap-2 px-1">
                      <Dot status={s.status} />
                      <span className="truncate text-[13px] font-medium">{s.name}</span>
                    </span>
                  )}
                </button>
              </li>
              ),
            )}
          </ul>
        </section>
      )}

      {open !== null && run.screens[open] && <ScreenDrawer run={run} index={open} onClose={close} onMove={move} />}
    </div>
  );
}
