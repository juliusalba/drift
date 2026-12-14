import { EmptyState } from '@/components/EmptyState';
import { RunView } from '@/components/RunView';
import { Shell } from '@/components/Shell';
import { getRun, listRuns, repoDir } from '@/lib/data';

export const dynamic = 'force-dynamic';

export default async function Home() {
  const runs = await listRuns();
  const run = runs[0] ? await getRun(runs[0].id) : null;
  return (
    <Shell project={run?.project} runs={runs} currentId={run?.id}>
      {run ? <RunView key={run.id} run={run} isLatest history={runs} /> : <EmptyState repo={repoDir()} />}
    </Shell>
  );
}
