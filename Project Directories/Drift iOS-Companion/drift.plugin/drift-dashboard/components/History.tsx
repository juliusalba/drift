import clsx from 'clsx';
import Link from 'next/link';
import { fullDate, timeAgo } from '@/lib/format';
import type { RunSummary } from '@/lib/types';
import { runWords } from './bits';

function Bar({ run }: { run: RunSummary }) {
  if (!run.screens) return <span className="h-1.5 w-full rounded-full bg-bad-soft" />;
  if (run.clean === run.screens && run.findings) return <span className="block h-1.5 w-full rounded-full bg-warn" aria-hidden />;
  const ok = (run.clean / run.screens) * 100;
  return (
    <span className="flex h-1.5 w-full overflow-hidden rounded-full bg-warn" aria-hidden>
      <span className="h-full bg-ok" style={{ width: `${ok}%` }} />
    </span>
  );
}

export function History({ runs, currentId }: { runs: RunSummary[]; currentId: string }) {
  return (
    <section aria-labelledby="history-h" className="rounded-2xl bg-sunken p-1.5">
      <h2 id="history-h" className="px-2.5 pb-2 pt-1.5 text-[13px] font-medium text-ink-2">
        History
      </h2>
      <ol className="space-y-0.5">
        {runs.map((run) => {
          const current = run.id === currentId;
          const words = runWords[run.status];
          return (
            <li key={run.id}>
              <Link
                href={`/runs/${run.id}`}
                aria-current={current ? 'page' : undefined}
                className={clsx(
                  'grid grid-cols-[1fr_auto] items-center gap-x-3 gap-y-1.5 rounded-xl px-2.5 py-2',
                  current ? 'bg-surface shadow-1' : 'hover:bg-surface/70',
                )}
              >
                <span className="truncate text-[13px] font-medium" title={fullDate(run.timestamp)}>
                  {timeAgo(run.timestamp)}
                </span>
                <span className={clsx('text-[12px] tabular-nums', run.screens ? 'text-ink-2' : words.tone)}>
                  {!run.screens
                    ? words.label
                    : run.clean === run.screens && run.findings
                      ? `${run.findings} finding${run.findings === 1 ? '' : 's'}`
                      : `${run.clean}/${run.screens} clean`}
                </span>
                <span className="col-span-2">
                  <Bar run={run} />
                </span>
              </Link>
            </li>
          );
        })}
      </ol>
    </section>
  );
}
