import type { ReactNode } from "react";

export const metadata = {
  title: "Ciallo Vinext React 19 Streaming SSR",
};

export default function RootLayout({ children }: { children: ReactNode }) {
  return (
    <html lang="en">
      <body>{children}</body>
    </html>
  );
}
