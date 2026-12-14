import clsx from 'clsx';
import type { RunStatus, Screen, ScreenStatus } from '@/lib/types';

export const screenTone: Record<ScreenStatus, string> = {
  pass: 'bg-ok',
  review: 'bg-warn',
  fail: 'bg-bad',
};

export function Dot({ status, className }: { status: ScreenStatus; className?: string }) {
  return <span className={clsx('inline-block size-2 shrink-0 rounded-full', screenTone[status], className)} aria-hidden />;
}

export const runWords: Record<RunStatus, { label: string; tone: string }> = {
  pass: { label: 'All clean', tone: 'text-ok' },
  needs_review: { label: 'Needs attention', tone: 'text-warn' },
  fail: { label: 'Check failed', tone: 'text-bad' },
  no_evidence: { label: 'Nothing captured', tone: 'text-bad' },
  unknown: { label: 'Unknown', tone: 'text-ink-3' },
};

/** One segment per captured screen, in capture order. Reads like a test-run strip. */
export function ScreenStrip({ screens, className }: { screens: Pick<Screen, 'status' | 'name'>[]; className?: string }) {
  if (!screens.length) return <div className={clsx('h-1.5 rounded-full bg-sunken', className)} />;
  return (
    <div className={clsx('flex h-1.5 gap-0.5', className)} role="img" aria-label={`${screens.filter((s) => s.status === 'pass').length} of ${screens.length} screens clean`}>
      {screens.map((s, i) => (
        <span key={i} title={s.name} className={clsx('h-full flex-1 first:rounded-l-full last:rounded-r-full', screenTone[s.status])} />
      ))}
    </div>
  );
}

export function Chip({ tone, children }: { tone: 'bad' | 'warn' | 'neutral'; children: React.ReactNode }) {
  return (
    <span
      className={clsx(
        'inline-flex h-5 items-center whitespace-nowrap rounded-md px-1.5 text-[12px] font-medium tabular-nums',
        tone === 'bad' && 'bg-bad-soft text-bad',
        tone === 'warn' && 'bg-warn-soft text-warn',
        tone === 'neutral' && 'bg-sunken text-ink-2',
      )}
    >
      {children}
    </span>
  );
}

export function errorCounts(s: Screen) {
  const consoleErrors = s.console.filter((c) => c.type === 'pageerror' || c.level === 'error').length;
  const warnings = s.console.filter((c) => c.level === 'warning').length;
  return { consoleErrors, warnings, network: s.network.length, problems: s.problems.length };
}

export function ScreenChips({ screen }: { screen: Screen }) {
  const c = errorCounts(screen);
  return (
    <span className="flex flex-wrap gap-1">
      {c.problems > 0 && <Chip tone="bad">{c.problems === 1 ? '1 problem' : `${c.problems} problems`}</Chip>}
      {c.consoleErrors > 0 && <Chip tone="bad">{c.consoleErrors === 1 ? '1 console error' : `${c.consoleErrors} console errors`}</Chip>}
      {c.network > 0 && <Chip tone="bad">{c.network === 1 ? '1 failed request' : `${c.network} failed requests`}</Chip>}
      {c.warnings > 0 && <Chip tone="warn">{c.warnings === 1 ? '1 warning' : `${c.warnings} warnings`}</Chip>}
    </span>
  );
}
