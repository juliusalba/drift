import type { Metadata } from 'next';
import { GeistSans } from 'geist/font/sans';
import { GeistMono } from 'geist/font/mono';
import './globals.css';

export const metadata: Metadata = {
  title: 'Drift',
  description: 'Screens, errors and failed requests from your latest Drift check.',
};

// Runs before paint: saved choice wins, otherwise light during the day and dark at night.
const themeScript = `(() => {
  try {
    const saved = localStorage.getItem('drift-theme');
    const h = new Date().getHours();
    const dark = saved ? saved === 'dark' : (h < 7 || h >= 19);
    if (dark) document.documentElement.classList.add('dark');
  } catch {}
})();`;

export default function RootLayout({ children }: { children: React.ReactNode }) {
  return (
    <html lang="en" className={`${GeistSans.variable} ${GeistMono.variable}`} suppressHydrationWarning>
      <head>
        <script dangerouslySetInnerHTML={{ __html: themeScript }} />
      </head>
      <body className="min-h-dvh">{children}</body>
    </html>
  );
}
