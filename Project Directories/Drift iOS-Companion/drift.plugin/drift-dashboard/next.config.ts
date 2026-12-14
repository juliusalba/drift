import type { NextConfig } from 'next';

const nextConfig: NextConfig = {
  // The dashboard reads the user's project folder at request time; nothing is static.
  poweredByHeader: false,
};

export default nextConfig;
