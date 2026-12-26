import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  async headers() {
    return [
      {
        // Vercel/browsers would otherwise cache this indefinitely, which
        // would leave every deploy's offline behavior stuck on whatever
        // sw.js a client fetched first.
        source: "/sw.js",
        headers: [{ key: "Cache-Control", value: "no-cache" }],
      },
      {
        // One tap here shares ratings with another app, so no other site may
        // show the page inside its own.
        source: "/connect/:path*",
        headers: [{ key: "Content-Security-Policy", value: "frame-ancestors 'none'" }],
      },
    ];
  },
};

export default nextConfig;
