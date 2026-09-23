---
phase: 1
plan: 1
wave: 1
---

# Plan 1.1: Initialize Tauri Desktop Application

## Objective
Create the new `apps/desktop` Tauri project and configure the monorepo packages (`packages/ui` and `packages/model`) to prepare for UI porting.

## Context
- .gsd/SPEC.md
- package.json (root npm workspaces)

## Tasks

<task type="auto">
  <name>Initialize Tauri App</name>
  <files>apps/desktop</files>
  <action>
    Run the Tauri scaffolding command inside the root directory to generate the desktop app using React, TypeScript, and Vite.
    Command: `npx -y create-tauri-app@latest apps/desktop --manager npm --template react-ts`
    - Do NOT run interactively. Use the flags to automatically generate it.
    - Ensure it is placed in the `apps/desktop` folder.
  </action>
  <verify>test -f apps/desktop/src-tauri/tauri.conf.json</verify>
  <done>The desktop application folder exists with valid Tauri configuration.</done>
</task>

<task type="auto">
  <name>Scaffold Packages Directory</name>
  <files>packages/ui/package.json, packages/model/package.json</files>
  <action>
    Create the `packages/ui` and `packages/model` directories.
    Create a basic `package.json` in each directory specifying the package name (e.g., `@melo/ui` and `@melo/model`) and version.
  </action>
  <verify>cat packages/ui/package.json</verify>
  <done>The shared packages are scaffolded and ready for code.</done>
</task>

## Success Criteria
- [ ] Tauri `apps/desktop` project is fully initialized.
- [ ] `packages/ui` and `packages/model` exist with valid package.json files.
- [ ] The root `package.json` workspaces continue to recognize the new folders.
