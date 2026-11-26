import type { Metadata } from "next";
import { Inter } from "next/font/google";
import "./globals.css";
import { Providers } from "@/components/providers/Providers";
import { Toaster } from "sonner";

const inter = Inter({ subsets: ["latin"] });

export const metadata: Metadata = {
  title: "MELØ",
  description: "Listen differently.",
  referrer: "no-referrer",
};

export default function RootLayout({
  children,
}: Readonly<{
  children: React.ReactNode;
}>) {
  return (
    <html lang="en" className="dark">
      <body className={inter.className}>
        <Providers>
          {children}
          <Toaster 
            theme="dark" 
            position="top-center"
            duration={2400}
            toastOptions={{
              className: '!bg-black/95 !border !border-white/15 !text-white !shadow-[0_20px_50px_rgba(0,0,0,0.9),inset_0_1px_1px_rgba(255,255,255,0.22)] !backdrop-blur-3xl !rounded-full !px-5 !py-2.5 !text-xs !font-semibold tracking-tight',
            }}
          />
        </Providers>
      </body>
    </html>
  );
}
