// Opens the built app as a person would and walks its pages, with pictures.
//   node pc/smoke.mjs <pictures folder> <program> [arguments…]
// Fails when the window doesn't open, a page stays empty or the page throws.
import { spawn } from 'node:child_process';
import { copyFileSync, existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';

const [out, program, ...rest] = process.argv.slice(2);
const PORT = 9333;
mkdirSync(out, { recursive: true });
const wait = (ms) => new Promise((done) => setTimeout(done, ms));

const started = Date.now();
const app = spawn(program, [...rest, `--remote-debugging-port=${PORT}`, '--lang=it'], { stdio: ['ignore', 'pipe', 'pipe'] });
let output = '';
for (const stream of [app.stdout, app.stderr]) stream.on('data', (data) => (output += data));
let gone = null;
app.on('exit', (code) => (gone = code ?? 'signal'));

const problems = [];
try {
  let target;
  while (!target) {
    if (gone !== null) throw new Error(`the app closed by itself (${gone})`);
    if (Date.now() - started > 60_000) throw new Error('no window after 60 s');
    await wait(200);
    const pages = await fetch(`http://127.0.0.1:${PORT}/json`).then((r) => r.json()).catch(() => []);
    target = pages.find((page) => page.type === 'page' && page.url.startsWith('app://'));
  }
  const socket = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((open, fail) => ((socket.onopen = open), (socket.onerror = fail)));
  const waiting = new Map();
  let last = 0;
  const send = (method, params = {}) =>
    new Promise((done, fail) => {
      waiting.set(++last, [done, fail]);
      socket.send(JSON.stringify({ id: last, method, params }));
    });
  socket.onmessage = ({ data }) => {
    const message = JSON.parse(data);
    if (message.id) {
      const [done, fail] = waiting.get(message.id);
      message.error ? fail(new Error(message.error.message)) : done(message.result);
    } else if (message.method === 'Runtime.exceptionThrown') {
      const { text, exception } = message.params.exceptionDetails;
      problems.push(`${text} ${exception?.description ?? ''}`);
    }
  };
  const read = async (expression) => (await send('Runtime.evaluate', { expression, awaitPromise: true, returnByValue: true })).result.value;
  await send('Runtime.enable');

  while (!(await read(`!!document.querySelector('nav a')`))) {
    if (Date.now() - started > 90_000) throw new Error('the page never drew');
    await wait(100);
  }
  console.log(`menu on screen after ${Date.now() - started} ms, language ${await read('navigator.language')}`);

  const walk = [
    ['home', '/home', 9000],
    ['cerca', '/search', 5000],
    ['risultati', '/search?q=Lucio%20Dalla', 6000],
    ['novita', '/new', 5000],
    ['download', '/downloads', 1500],
    ['impostazioni', '/settings', 1200],
    ['account', '/settings/account', 1500],
    ['ascoltare-insieme', '/settings/listen-together', 1200],
    ['altri-dispositivi', '/settings/connect', 1200],
    ['addon', '/settings/addons', 1200],
    ['impostazioni-download', '/settings/downloads', 1200],
    ['riproduzione', '/settings/playback', 1200],
    ['contenuti', '/settings/content', 1200],
    ['qualita-audio', '/settings/audio', 1200],
    ['aspetto', '/settings/appearance', 1200],
    ['copertine-e-testi', '/settings/covers', 1200],
    ['i-tuoi-dati', '/settings/your-data', 1200],
    ['avanzate', '/settings/advanced', 1200],
    ['computer', '/settings/desktop', 1200],
    ['profilo', '/settings/profile', 1200],
    ['registro', '/settings/diagnostic-log', 1200],
    ['playlist-ai', '/ai-playlist', 1200],
    ['replay', '/replay', 1200],
    ['esplora', '/explore', 6000],
    ['radio', '/radio', 1500],
    ['equalizzatore', '/settings/equalizer', 1200],
    ['ai', '/settings/ai', 1200],
  ];
  for (const [name, path, ms] of walk) {
    await read(`history.pushState({}, '', ${JSON.stringify(path)}), dispatchEvent(new PopStateEvent('popstate')), 0`);
    await wait(ms);
    const text = await read(`document.querySelector('main')?.innerText ?? ''`);
    writeFileSync(join(out, `${name}.txt`), text);
    if (text.trim().length < 3) problems.push(`${path} is empty`);
    if (/Pagina non trovata/.test(text)) problems.push(`${path} is not a page`);
    const picture = await send('Page.captureScreenshot', { format: 'jpeg', quality: 80 });
    writeFileSync(join(out, `${name}.jpg`), Buffer.from(picture.data, 'base64'));
  }
  // Several songs of a playlist picked together. YouTube can be slow to answer here: then it is only said.
  await read(`history.pushState({}, '', '/playlist/VLRDCLAK5uy_kmPRjHDECIcuVwnKsx2Ng7fyNgFKWNJFs'), dispatchEvent(new PopStateEvent('popstate')), 0`);
  await wait(8000);
  const picked = await read(`(async () => {
    const next = () => new Promise((done) => setTimeout(done, 400));
    const more = document.querySelector('main button[aria-label^="Altre opzioni per"], main button[aria-label^="More options for"]');
    if (!more) return 'the playlist didn’t open';
    more.click();
    await next();
    [...document.querySelectorAll('[role=menuitem]')].find((item) => /^(Seleziona brani|Select songs)$/.test(item.innerText.trim()))?.click();
    await next();
    [...document.querySelectorAll('main [role=checkbox]')].slice(0, 3).forEach((box) => box.click());
    await next();
    return document.querySelector('[role=toolbar]')?.innerText ?? 'no selection bar';
  })()`);
  console.log(`picked songs: ${JSON.stringify(picked)}`);
  if (/no selection bar/.test(picked)) problems.push('songs couldn’t be picked in a playlist');
  writeFileSync(join(out, 'scelta-brani.jpg'), Buffer.from((await send('Page.captureScreenshot', { format: 'jpeg', quality: 80 })).data, 'base64'));
  // A shared folder on this machine, opened by name and password as a NAS would be.
  if (process.env.SHARE_PASSWORD) {
    const found = await read(`(async () => {
      const { network } = window.bitchordDesktop;
      const share = { smb_host: 'localhost', smb_share: 'BitChordMusic', smb_base_path: '', smb_username: ${JSON.stringify(process.env.SHARE_USER)} };
      const password = ${JSON.stringify(process.env.SHARE_PASSWORD)};
      const wrong = await network.test('smb', { ...share, password: 'wrong' });
      const right = await network.test('smb', { ...share, password });
      await network.save('smb', { ...share, password });
      const list = await network.list('smb');
      const song = list?.songs?.[0];
      const piece = song && await fetch('bitchord-net://song/' + encodeURIComponent(song.id), { headers: { range: 'bytes=0-3' } });
      return { wrong, right, songs: list?.songs, piece: piece && [piece.status, await piece.text()] };
    })()`);
    console.log(`shared folder: ${JSON.stringify(found)}`);
    if (found.wrong?.reason !== 'signIn') problems.push('a wrong password for the shared folder wasn’t noticed');
    if (!found.right?.ok || found.songs?.[0]?.title !== 'Futura' || found.piece?.join() !== '206,RIFF') problems.push('the shared folder couldn’t be read');
    await read(`history.pushState({}, '', '/network/smb'), dispatchEvent(new PopStateEvent('popstate')), 0`);
    await wait(2500);
    const picture = await send('Page.captureScreenshot', { format: 'jpeg', quality: 80 });
    writeFileSync(join(out, 'cartella-condivisa.jpg'), Buffer.from(picture.data, 'base64'));
  }
  // Karaoke's and Automix's models, on the computer's own threads: for a while neither ever answered in the
  // packaged app, and nothing said so. The workers' names change with every build, so they are read from it.
  const packed = join(dirname(program), 'resources', 'app.asar');
  if (existsSync(packed)) {
    const files = readFileSync(packed).toString('latin1');
    const [karaoke, automix, top] = ['karaoke', 'models', 'top'].map((name) => files.match(new RegExp(`${name}\\.worker-[\\w-]+\\.js`))?.[0]);
    const heard = await read(`(async () => {
      const fetched = await window.bitchordDesktop.models.download(['beat_this_final0_q8.onnx', 'vocals_umxhq_int8.onnx', 'stems_scnet_q8.onnx']).catch(String);
      const noise = (rate, seconds) => Float32Array.from({ length: rate * seconds }, (_, i) => Math.sin(i / 20) * (i % (rate / 2) < 2000 ? 0.8 : 0.1));
      const ask = (file, message) => new Promise((done) => {
        const started = performance.now();
        const worker = new Worker('/assets/' + file, { type: 'module' });
        const end = (what) => { clearTimeout(late); worker.terminate(); done(what + ' in ' + Math.round(performance.now() - started) + ' ms'); };
        const late = setTimeout(() => end('no answer'), 60000);
        worker.onerror = (e) => end('error ' + e.message);
        worker.onmessage = ({ data }) => end(data.error || data.message || (data.gone && 'gave up: ' + data.gone) || (data.values?.length || data.result?.vocals?.length ? 'answered' : 'empty answer'));
        worker.postMessage(message);
      });
      const modelBase = 'bitchord-model://local/';
      const side = noise(44100, 10);
      return {
        fetched,
        isolated: crossOriginIsolated,
        karaoke: await ask(${JSON.stringify(karaoke)}, { id: 'x', index: 0, left: side, right: side, modelBase, quality: 'fast' }),
        voice: await ask(${JSON.stringify(karaoke)}, { id: 'x', index: 0, left: noise(44100, 7), right: noise(44100, 7), modelBase, quality: 'high' }),
        automix: await ask(${JSON.stringify(automix)}, { type: 'models', fileKey: 'x', modelBase, beatWindows: [{ offsetSec: 0, pcm: noise(22050, 20) }], vocalWindows: [{ offsetSec: 0, left: side, right: side }] }),
        // The graphics card's model is 464 MB and isn't fetched here, and there is no card: it has to say so at once.
        top: await ask(${JSON.stringify(top)}, { id: 'x', index: 0, left: side, right: side, modelBase, quality: 'top' }),
      };
    })()`);
    console.log(`models: ${JSON.stringify(heard)}`);
    // Without the network there is nothing to try; with the models there, each must answer.
    if (heard?.fetched === true) for (const name of ['karaoke', 'voice', 'automix']) if (!/^answered/.test(heard[name])) problems.push(`${name}'s model: ${heard[name]}`);
    if (!/^gave up/.test(heard?.top)) problems.push(`the graphics card's model didn't step aside: ${heard?.top}`);
  }
  console.log(`page memory ${Math.round((await read('performance.memory.usedJSHeapSize')) / 1e6)} MB`);
  if (gone !== null) problems.push(`the app closed by itself (${gone})`);
} catch (error) {
  problems.push(String(error));
}
writeFileSync(join(out, 'output.txt'), output);
try {
  await wait(700);
  copyFileSync(join(homedir(), 'Music', 'BitChord', 'log', 'bitchord.log'), join(out, 'bitchord.log'));
} catch (error) {
  problems.push(`no diagnostic log: ${error}`);
}
app.kill();
if (problems.length) {
  console.error(problems.join('\n'));
  process.exit(1);
}
console.log('every page opened');
process.exit(0);
