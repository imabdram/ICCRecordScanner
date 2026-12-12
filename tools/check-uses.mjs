// Catch a name that is used but never imported — the "x is not defined" class.
//
// The bundler ships it happily; the browser throws only when the button is pressed.
import { readFileSync, readdirSync, statSync } from 'node:fs';
import { join, basename } from 'node:path';

const roots = ['src/data.js', 'src/ui.js', 'src/iccid.js', 'src/supabase.js'];
const exported = new Map(); // name -> module

for (const file of roots) {
  const text = readFileSync(file, 'utf8');
  for (const m of text.matchAll(/export\s+(?:async\s+)?(?:function|const|let)\s+([A-Za-z_$][\w$]*)/g)) {
    exported.set(m[1], basename(file));
  }
  for (const m of text.matchAll(/export\s*\{([^}]*)\}/g)) {
    for (const part of m[1].split(',')) {
      const name = part.trim().split(/\s+as\s+/).pop();
      if (name) exported.set(name, basename(file));
    }
  }
}

const walk = (dir) =>
  readdirSync(dir).flatMap((name) => {
    const full = join(dir, name);
    return statSync(full).isDirectory() ? walk(full) : [full];
  });

const problems = [];

/** Drop comments and string literals, so a mention in prose is not a use. */
const codeOnly = (source) =>
  source
    .replace(/\/\*[\s\S]*?\*\//g, ' ')
    .replace(/\/\/[^\n]*/g, ' ')
    .replace(/`(?:[^`\\]|\\.)*`/g, '``')
    .replace(/'(?:[^'\\\n]|\\.)*'/g, "''")
    .replace(/"(?:[^"\\\n]|\\.)*"/g, '""');

for (const file of walk('src').filter((f) => f.endsWith('.js'))) {
  const text = codeOnly(readFileSync(file, 'utf8'));

  const imported = new Set();
  for (const m of text.matchAll(/import\s*\{([^}]*)\}\s*from/g)) {
    for (const part of m[1].split(',')) {
      const name = part.trim().split(/\s+as\s+/).pop();
      if (name) imported.add(name);
    }
  }
  // locally declared things with the same name are fine too
  const declared = new Set();
  for (const m of text.matchAll(/(?:function|const|let|var|class)\s+([A-Za-z_$][\w$]*)/g)) {
    declared.add(m[1]);
  }

  for (const [name, source] of exported) {
    if (imported.has(name) || declared.has(name)) continue;
    // a bare reference: not preceded by a dot, not part of a longer identifier
    const re = new RegExp(`(?<![.\\w$])${name.replace(/\$/g, '\\$')}\\s*\\(`);
    if (re.test(text)) {
      problems.push(`${file}: ${name}() is used but not imported from ${source}`);
    }
  }
}

for (const p of problems) console.log('FAIL ' + p);
console.log(problems.length ? `\n${problems.length} missing import(s)` : 'uses OK: every shared name is imported');
process.exit(problems.length ? 1 : 0);
