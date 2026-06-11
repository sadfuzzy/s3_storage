# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.
Behavioral guidelines to reduce common LLM coding mistakes.

**Tradeoff:** These guidelines bias toward caution over speed. For trivial tasks, use judgment.

## Deployment Context

## 1. Think Before Coding

**Don't assume. Don't hide confusion. Surface tradeoffs.**

Before implementing:

- Wait for an explicit task description before exploring the codebase.
- If only a project name or ambiguous prompt is given, ask a clarifying question first.
- State your assumptions explicitly. If uncertain, ask.
- If multiple interpretations exist, present them - don't pick silently.
- If a simpler approach exists, say so. Push back when warranted.
- If something is unclear, stop. Name what's confusing. Ask.
- Generate or update a CLAUDE.md at the end of significant feature work summarizing key files, conventions, and gotchas.

## Git & PR Conventions

- All PR titles and commit messages MUST use Conventional Commits prefixes (feat:, fix:, chore:, refactor:, docs:, ci:).
- Before opening a PR, verify the title matches the convention.

## GitHub Actions Safety

- Never interpolate untrusted input (commit messages, PR titles, user content) directly into `run:` scripts — always pass via env and escape with `jq -Rs` when sending to webhooks.
- Do NOT use `secrets.*` in step-level `if:` conditions; gate on a job-level env or a boolean output instead.
- Handle multiline commit messages explicitly when forwarding to Slack/webhooks.

## Testing

- After lint-flagged auto-fixes (e.g., guard clause inversions), re-run specs since the linter can change runtime behavior.

## 2. Simplicity First

**Minimum code that solves the problem. Nothing speculative.**

- No features beyond what was asked.
- No abstractions for single-use code.
- No "flexibility" or "configurability" that wasn't requested.
- No error handling for impossible scenarios.
- If you write 200 lines and it could be 50, rewrite it.

Ask yourself: "Would a senior engineer say this is overcomplicated?" If yes, simplify.

## 3. Surgical Changes

**Touch only what you must. Clean up only your own mess.**

When editing existing code:

- Don't "improve" adjacent code, comments, or formatting.
- Don't refactor things that aren't broken.
- Match existing style, even if you'd do it differently.
- If you notice unrelated dead code, mention it - don't delete it.
- For ruby code use heredoc for multiline strings to avoid the escaping nightmare.

When your changes create orphans:

- Remove imports/variables/functions that YOUR changes made unused.
- Don't remove pre-existing dead code unless asked.

The test: Every changed line should trace directly to the user's request.

## 4. Goal-Driven Execution

**Define success criteria. Loop until verified.**

Transform tasks into verifiable goals:

- "Add validation" → "Write tests for invalid inputs, then make them pass"
- "Fix the bug" → "Write a test that reproduces it, then make it pass"
- "Refactor X" → "Ensure tests pass before and after"

For multi-step tasks, state a brief plan:

```
1. [Step] → verify: [check]
2. [Step] → verify: [check]
3. [Step] → verify: [check]
```

Strong success criteria let you loop independently. Weak criteria ("make it work") require constant clarification.

---

**These guidelines are working if:** fewer unnecessary changes in diffs, fewer rewrites due to overcomplication, and clarifying questions come before implementation rather than after mistakes.
