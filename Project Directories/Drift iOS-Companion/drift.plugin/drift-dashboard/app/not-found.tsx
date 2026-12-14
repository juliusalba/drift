import Link from 'next/link';

export default function NotFound() {
  return (
    <main className="mx-auto mt-24 max-w-md px-6 text-center">
      <h1 className="text-[20px] font-semibold tracking-tight">That check isn’t here</h1>
      <p className="mt-2 text-ink-2">It may have been deleted from drift-reports.</p>
      <Link href="/" className="mt-5 inline-flex h-9 items-center rounded-lg bg-accent px-3.5 text-[13px] font-medium text-accent-ink">
        Back to the latest check
      </Link>
    </main>
  );
}
