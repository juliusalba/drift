import path from 'path';
import { repoDir } from '@/lib/data';
import type { RunSummary } from '@/lib/types';
import { History } from './History';
import { TopBar } from './TopBar';

export function Shell({
  project,
  runs,
  currentId,
  children,
}: {
  project?: string;
  runs: RunSummary[];
  currentId?: string;
  children: React.ReactNode;
}) {
  const repo = repoDir();
  return (
    <>
      <TopBar project={project || path.basename(repo)} repo={repo} />
      <main className="mx-auto grid max-w-[1320px] gap-6 px-4 py-6 sm:px-6 lg:grid-cols-[minmax(0,1fr)_280px] lg:py-8">
        {children}
        {runs.length > 0 && currentId && (
          <aside className="lg:sticky lg:top-20 lg:self-start">
            <History runs={runs} currentId={currentId} />
          </aside>
        )}
      </main>
    </>
  );
}
