// Plain-JS variant. Re-enables the checks TypeScript would otherwise make redundant.
import js from "@eslint/js";
import globals from "globals";
import repo from "@repo/eslint-plugin";

export default [
  // packages/eslint-plugin is vendored from the kit: plain JS with its own
  // conventions. check-gates.sh protects it from edits instead.
  {
    ignores: [
      "dist",
      "build",
      ".next",
      "coverage",
      "**/*.config.*",
      "packages/eslint-plugin",
    ],
  },
  js.configs.recommended,
  {
    languageOptions: {
      ecmaVersion: 2023,
      sourceType: "module",
      globals: { ...globals.node, ...globals.browser },
    },
    plugins: { "@repo": repo },
    rules: {
      "@repo/no-raw-db-client": "error",
      "@repo/no-dal-disable": "error",
      "no-undef": "error",
      "no-unused-vars": ["error", { argsIgnorePattern: "^_" }],
      "no-shadow": "error",
      "consistent-return": "error",
      "no-implicit-coercion": "error",
      eqeqeq: ["error", "always"],
      "prefer-const": "error",
      "no-var": "error",
      "no-console": ["warn", { allow: ["warn", "error"] }],
    },
  },
];
