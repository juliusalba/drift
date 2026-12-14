import { Terminal } from 'lucide-react';

export function EmptyState({ repo }: { repo: string }) {
  return (
    <section className="col-span-full mx-auto mt-10 w-full max-w-lg rounded-2xl bg-surface p-8 text-center shadow-2">
      <span className="mx-auto grid size-11 place-items-center rounded-xl bg-accent-soft text-accent">
        <Terminal className="size-5" />
      </span>
      <h1 className="mt-4 text-[20px] font-semibold tracking-tight">No checks yet</h1>
      <p className="mt-2 text-ink-2">
        Press <span className="font-medium text-ink">Run check</span> above, or run <code className="rounded bg-sunken px-1.5 py-0.5 font-mono text-[13px]">/drift:check</code> in Claude Code. Drift opens each screen of
        your app, saves a capture and lists every console error and failed request it sees.
      </p>
      <p className="mt-4 truncate font-mono text-[12px] text-ink-3" title={repo}>
        {repo}
      </p>
    </section>
  );
}
