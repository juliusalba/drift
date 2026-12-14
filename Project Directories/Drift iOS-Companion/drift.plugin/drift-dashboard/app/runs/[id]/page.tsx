import { notFound } from 'next/navigation';
import { RunView } from '@/components/RunView';
import { Shell } from '@/components/Shell';
import { getRun, listRuns } from '@/lib/data';

export const dynamic = 'force-dynamic';

export default async function RunPage({ params }: { params: Promise<{ id: string }> }) {
  const { id } = await params;
  const [run, runs] = await Promise.all([getRun(id), listRuns()]);
  if (!run) notFound();
  return (
    <Shell project={run.project} runs={runs} currentId={run.id}>
      <RunView key={run.id} run={run} isLatest={runs[0]?.id === run.id} history={runs} />
    </Shell>
  );
}
