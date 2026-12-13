import type { CapacitorConfig } from "@capacitor/cli";

const config: CapacitorConfig = {
  appId: "top.scriverse.app",
  appName: "叙界",
  loggingBehavior: "none",
  webDir: "dist/public",
  ios: { contentInset: "never" },
  plugins: {
    SystemBars: { initialViewportFitValueHint: "cover" }
  },
  server: {
    cleartext: true
  }
};

export default config;
