'use client';

import { Moon, Sun } from 'lucide-react';
import { useEffect, useState } from 'react';

export function ThemeToggle() {
  const [dark, setDark] = useState<boolean | null>(null);
  useEffect(() => setDark(document.documentElement.classList.contains('dark')), []);

  function toggle() {
    const root = document.documentElement;
    const next = !root.classList.contains('dark');
    root.classList.add('theme-switching');
    root.classList.toggle('dark', next);
    localStorage.setItem('drift-theme', next ? 'dark' : 'light');
    setDark(next);
    requestAnimationFrame(() => root.classList.remove('theme-switching'));
  }

  return (
    <button
      type="button"
      onClick={toggle}
      aria-label={dark ? 'Use light theme' : 'Use dark theme'}
      className="grid size-8 place-items-center rounded-lg text-ink-2 hover:bg-sunken hover:text-ink"
    >
      {dark ? <Sun className="size-4" /> : <Moon className="size-4" />}
    </button>
  );
}
