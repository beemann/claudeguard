---
id: no-any
severity: medium
applies_to:
  - "**/*.ts"
  - "**/*.tsx"
  - "**/*.mts"
  - "**/*.cts"
enabled: true
detect:
  - ': *any\b'
  - '\bas +any\b'
  - '< *any *[,>]'
  - ', *any *[,>]'
  - '= *any *[,>;]'
  - '=> *any\b'
  - '[|&] *any\b'
  - '\bany\[\]'
  - '@ts-ignore'
  - '@ts-nocheck'
  - 'no-explicit-any'
---

# No `any`, no silent escape hatches

**FAIL** when the diff adds an explicit `any` type or a type-safety escape
hatch in TypeScript.

Trip on added lines containing:

- `: any`, `as any`, `<any>`, `any[]`
- `any` as a type argument or default: `Array<any>`, `Record<string, any>`,
  `Map<K, any>`, `<T = any>`, `type X = any`
- `any` in a union or intersection, or as an arrow return type:
  `string | any`, `() => any`
- `// @ts-ignore` and `// @ts-nocheck`
- `@typescript-eslint/no-explicit-any` disable comments

Every item above has a `detect` pattern and a line in
`fixtures/no-any/should-fail.txt`: under the hybrid procedure only candidates are
adjudicated, so a trip condition without a pattern would never be looked at.

**Why:** `any` disables the type checker exactly where bugs hide — at
boundaries and on untrusted input. "Explicit is King": prefer `unknown` plus a
narrowing guard, a real interface, or a generic.

**Suggestion:** replace `any` with `unknown` + a type guard, a precise
interface, or a generic parameter. For genuinely dynamic shapes use `unknown`
and validate (e.g. Zod) before use.

**Exemptions:** `*.d.ts`, `*.d.mts` and `*.d.cts` ambient declarations wrapping
untyped third-party code, and generated files. A `// @ts-expect-error` with an
adjacent explanation is acceptable where a fix is genuinely out of scope.

**Extensions are listed, not implied.** A git glob matches the name as written:
`**/*.ts` does not match `.mts` or `.cts`, so ES-module and CommonJS TypeScript
are listed on their own. TypeScript in the frontmatter of `.astro` files (or in a
`<script>` block of `.vue` or `.svelte`) is not covered: the detect patterns
would also match the template around it.
