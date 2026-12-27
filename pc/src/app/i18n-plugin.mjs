// Puts `t('…')` around the texts of the interface that src/i18n/it.json
// translates, while the app is being built. Upstream writes its texts straight
// into the screens; wrapping them here instead of by hand keeps every new
// version of BitChord-PC easy to take in: a text that changed simply stays
// English until it.json has it.
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { parseSync } from 'vite';

const words = JSON.parse(readFileSync(new URL('./src/i18n/it.json', import.meta.url), 'utf8'));
const runtime = fileURLToPath(new URL('./src/i18n/t.ts', import.meta.url)).replaceAll('\\', '/');

const COMPARISONS = new Set(['===', '!==', '==', '!=', 'in', 'instanceof']);
/** Attributes and fields that carry identifiers, never words to read. */
const NOT_WORDS = new Set(['className', 'key', 'id', 'kind', 'type', 'code', 'href', 'src', 'style', 'to', 'Range', 'Origin']);
/** Files whose words are read by programs: a lyrics format, YouTube's sign-off. */
const NOT_SCREENS = /[\\/](lyrics[\\/]ttml|playback[\\/]youtube[\\/]botguard)\.ts$/;
/** Calls whose text goes to a log, a file or another program. */
const NOT_SHOWN = new Set(['log', 'logTo', 'warn', 'info', 'error', 'debug', 'setRequestHeader', 'querySelector', 'has', 'startsWith', 'endsWith', 'indexOf', 'test', 'match', 'replace', 'replaceAll', 'split', 'join']);

/** A JSX text as React shows it: lines trimmed and joined, inner spaces kept. */
function shownText(raw) {
  const lines = raw.split(/\r\n|\n|\r/);
  return lines
    .map((line, i) => {
      let text = line.replace(/\t/g, ' ');
      if (i > 0) text = text.replace(/^ +/, '');
      if (i < lines.length - 1) text = text.replace(/ +$/, '');
      return text;
    })
    .filter(Boolean)
    .join(' ');
}

/** The [code] of [file] with its texts wrapped, or null when it has none. [found] hears of each. */
export function wrapTexts(file, code, found = () => {}) {
  const jsx = /x$/.test(file);
  const { program, errors } = parseSync(file, code, { lang: jsx ? 'tsx' : 'ts', astType: 'js' });
  if (errors.length) throw new Error(`${file}: ${errors[0].message}`);
  const edits = [];
  const put = (node, text, by) => {
    found(text, node, code);
    edits.push([node.start, node.end, by]);
  };

  // [parent] and [slot] say what the node is used for.
  const visit = (node, parent, slot) => {
    if (!node || typeof node !== 'object') return;
    if (Array.isArray(node)) {
      for (const child of node) visit(child, parent, slot);
      return;
    }
    if (typeof node.type !== 'string') return;
    if (/^TS(?!AsExpression|NonNull|Satisfies)/.test(node.type) || node.type === 'ImportDeclaration' || node.type === 'ExportAllDeclaration') return;

    if (node.type === 'JSXText') {
      const shown = shownText(node.value);
      const text = shown.trim();
      // Some texts carry their space with them ("· {0} left").
      // "jsx:of": a word too common to be translated anywhere but on screen.
      const key = [shown, text, `jsx:${text}`].find((one) => one in words);
      if (!key) return;
      const before = key === shown ? '' : shown.slice(0, shown.length - shown.trimStart().length);
      const after = key === shown ? '' : shown.slice(shown.trimEnd().length);
      const call = `__t(${JSON.stringify(key)})`;
      put(node, key, `{${[before && JSON.stringify(before), call, after && JSON.stringify(after)].filter(Boolean).join(' + ')}}`);
      return;
    }
    // One or many ("song" / "songs", "" / "s"), chosen by the screen itself.
    if (node.type === 'ConditionalExpression' && isText(node.consequent) && isText(node.alternate)) {
      const pair = `${node.consequent.value}|${node.alternate.value}`;
      if (pair in words && (pair !== '|s' || parent?.type === 'JSXExpressionContainer')) {
        put(node, pair, `__t(${JSON.stringify(pair)}).split('|')[(${code.slice(node.test.start, node.test.end)}) ? 0 : 1]`);
        return;
      }
    }
    const literal = node.type === 'Literal' && typeof node.value === 'string';
    if (literal || node.type === 'TemplateLiteral') {
      const text = literal ? node.value : node.quasis.map((quasi, i) => quasi.value.cooked + (i < node.expressions.length ? `{${i}}` : '')).join('');
      if (text in words && isShown(parent, slot)) {
        // The values of a template may hold texts of their own.
        const values = literal ? '' : node.expressions.map((one) => `, ${inner(one)}`).join('');
        const call = `__t(${JSON.stringify(text)}${values})`;
        put(node, text, parent?.type === 'JSXAttribute' ? `{${call}}` : call);
        return;
      }
      if (literal) return;
    }
    for (const [name, child] of Object.entries(node)) {
      if (name === 'start' || name === 'end' || name === 'type') continue;
      visit(child, node, name);
    }
  };

  /** A template's value with its own texts wrapped. */
  const inner = (node) => {
    const at = edits.length;
    visit(node, null, '');
    const own = edits.splice(at);
    return `(${apply(code.slice(node.start, node.end), own, node.start)})`;
  };

  visit(program, null, '');
  if (!edits.length) return null;
  return `${apply(code, edits, 0)}\nimport { t as __t } from ${JSON.stringify(runtime)};\n`;
}

const isText = (node) => node.type === 'Literal' && typeof node.value === 'string';

function isShown(parent, slot) {
  if (!parent) return true;
  switch (parent.type) {
    case 'BinaryExpression':
      // A label is compared with a label, both translated.
      return !COMPARISONS.has(parent.operator) || [parent.left, parent.right].some((side) => side.property?.name === 'label' || side.expression?.property?.name === 'label');
    case 'SwitchCase':
      return slot !== 'test';
    case 'MemberExpression':
      return false;
    case 'Property':
      return slot !== 'key' && !NOT_WORDS.has(parent.key.name ?? parent.key.value);
    case 'JSXAttribute':
      return !NOT_WORDS.has(parent.name.name) && !/^data-/.test(parent.name.name ?? '');
    case 'CallExpression': {
      const called = parent.callee.property?.name ?? parent.callee.name;
      return !NOT_SHOWN.has(called);
    }
    case 'NewExpression':
      return /Error$/.test(parent.callee.name ?? '');
    case 'TaggedTemplateExpression':
    case 'ExpressionStatement':
      return false;
    default:
      return true;
  }
}

function apply(code, edits, offset) {
  let out = '';
  let at = 0;
  for (const [start, end, by] of [...edits].sort((a, b) => a[0] - b[0])) {
    out += code.slice(at, start - offset) + by;
    at = end - offset;
  }
  return out + code.slice(at);
}

const wanted = (file) => /\.tsx?$/.test(file) && !/\.test\.|[\\/]node_modules[\\/]|[\\/]i18n[\\/]/.test(file) && !NOT_SCREENS.test(file);

/** For Vite: the site. */
export function italian() {
  return {
    name: 'bitchord-italian',
    enforce: 'pre',
    transform(code, id) {
      const file = id.split('?')[0];
      if (!wanted(file)) return null;
      const wrapped = wrapTexts(file, code);
      return wrapped === null ? null : { code: wrapped, map: null };
    },
  };
}

/** For esbuild: the desktop's main process. */
export function italianForEsbuild() {
  return {
    name: 'bitchord-italian',
    setup(build) {
      build.onLoad({ filter: /[\\/]desktop[\\/]src[\\/].*\.ts$/ }, ({ path }) => {
        if (!wanted(path)) return undefined;
        const wrapped = wrapTexts(path, readFileSync(path, 'utf8'));
        return wrapped === null ? undefined : { contents: wrapped, loader: 'ts' };
      });
    },
  };
}

/**
 * The tray's little window, a page of its own with no build: its texts are
 * asked of `tr`, which the page is given with the words it uses.
 */
export function italianPage(html) {
  const used = {};
  const known = (text) => {
    if (!(text in words)) return false;
    used[text] = words[text];
    return true;
  };
  for (const [, text] of html.matchAll(/>\s*([^<>{}]+?)\s*</g)) known(text);
  for (const [, text] of html.matchAll(/\b(?:title|aria-label)="([^"]+)"/g)) known(text);
  // 'Pause' → tr('Pause'), only in the page's own script.
  const at = html.lastIndexOf('<script');
  const script = html.slice(at).replace(/'([^'\n]+)'/g, (whole, text) => (/^[A-Z]/.test(text) && known(text) ? `tr(${whole})` : whole));
  const start = `<script>
      const trWords = /^it\\b/i.test(new URLSearchParams(location.search).get('language') || navigator.language) ? ${JSON.stringify(used)} : {};
      const tr = (text) => trWords[text] ?? text;
      for (const el of document.querySelectorAll('body *')) {
        for (const name of ['title', 'aria-label']) if (el.hasAttribute(name)) el.setAttribute(name, tr(el.getAttribute(name)));
        if (!el.children.length && el.textContent.trim() && el.tagName !== 'SCRIPT') el.textContent = tr(el.textContent.trim());
      }
    </script>
    `;
  return html.slice(0, at) + start + script;
}
