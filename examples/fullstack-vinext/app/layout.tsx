import type { ReactNode } from "react";

export const metadata = {
  title: "Ciallo + Vinext React 19 Streaming SSR",
};

export default function RootLayout({ children }: { children: ReactNode }) {
  return (
    <html lang="en">
      <body
        style={{
          margin: 0,
          minHeight: "100vh",
          background: "radial-gradient(circle at top, #172554 0%, #0b1020 55%, #070b14 100%)",
          color: "#e6edf8",
          fontFamily: 'ui-sans-serif, system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif',
        }}
      >
        <div style={{ maxWidth: "820px", margin: "0 auto", padding: "2.5rem 1.25rem 4rem" }}>
          {children}
        </div>
      </body>
    </html>
  );
}
