import { defineConfig } from 'vitest/config';
import path from 'path';

export default defineConfig({
  test: {
    globals: true,
    environment: 'node',
    setupFiles: ['./tests/setup.ts'],
    include: [
      'packages/**/*.test.ts',
      'packages/**/*.spec.ts',
      'tests/**/*.test.ts',
    ],
  },
  resolve: {
    alias: {
      '@melo/ui': path.resolve(import.meta.dirname, 'packages/ui/src'),
    },
  },
});
