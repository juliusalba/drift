import Link from 'next/link';
import { CheckControl } from './CheckControl';
import { ThemeToggle } from './ThemeToggle';

export function TopBar({ project, repo }: { project: string; repo: string }) {
  return (
    <header className="sticky top-0 z-30 border-b border-line bg-bg">
      <div className="mx-auto flex h-14 max-w-[1320px] items-center gap-3 px-4 sm:px-6">
        <Link href="/" className="flex shrink-0 items-center gap-2 font-semibold tracking-tight">
          <span className="grid size-6 place-items-center rounded-md bg-ink text-[13px] font-bold text-bg">d</span>
          <span className="hidden sm:inline">drift</span>
        </Link>
        <span className="text-line-strong" aria-hidden>
          /
        </span>
        <span className="min-w-0 truncate font-medium" title={repo}>
          {project}
        </span>
        <div className="ml-auto flex min-w-0 items-center gap-1.5">
          <ThemeToggle />
          <CheckControl />
        </div>
      </div>
    </header>
  );
}
