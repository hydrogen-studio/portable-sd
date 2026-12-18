#!/usr/bin/env python3
"""Local SD web UI for Linux. Serves ui.html on http://localhost:7860 and runs stable-diffusion.cpp per request.
Standard library only: no pip install needed."""
import json, os, random, re, subprocess, sys, threading, time, webbrowser
from datetime import datetime
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parent
PORT = 7860
OUT = ROOT / 'outputs'
MODELS = ROOT / 'models'
OUT.mkdir(exist_ok=True)
MODELS.mkdir(exist_ok=True)
ALLOWED_HOSTS = {f'localhost:{PORT}', f'127.0.0.1:{PORT}'}
ALLOWED_ORIGINS = {f'http://{h}' for h in ALLOWED_HOSTS}

gen_lock = threading.Lock()
job = None          # running install / shrink job
job_msg = ''


def find_exe(backend):
    d = ROOT / 'bin' / backend
    for name in ('sd-cli', 'sd'):
        for p in d.rglob(name):
            if p.is_file():
                p.chmod(p.stat().st_mode | 0o111)
                return p
    return None


def clamp(v, lo, hi):
    return max(lo, min(hi, v))


def to_int(v, default=0):
    try:
        return int(float(v))
    except (TypeError, ValueError):
        return default


def to_float(v, default=0.0):
    try:
        return float(v)
    except (TypeError, ValueError):
        return default


def list_models():
    out = []
    for f in sorted(MODELS.iterdir()):
        if (f.is_file() and f.suffix.lower() in ('.safetensors', '.gguf', '.ckpt')
                and not re.match(r'(?i)^(taesd|vae)', f.name) and '.part.' not in f.name):
            out.append({'name': f.name, 'gb': round(f.stat().st_size / 1e9, 2)})
    return out


def run_env(exe):
    env = dict(os.environ)
    env['LD_LIBRARY_PATH'] = str(exe.parent) + ':' + env.get('LD_LIBRARY_PATH', '')
    return env


def job_status():
    global job, job_msg
    j = job
    if not j:
        return job_msg
    name = j['final'].name
    if j['p'].poll() is None:
        mb = int(j['part'].stat().st_size / 1048576) if j['part'].exists() else 0
        return f'Working on {name} ({mb} MB written)...'
    if j['p'].returncode == 0 and j['part'].exists():
        j['part'].replace(j['final'])
        job_msg = f'Ready: {name}'
    else:
        job_msg = f'Failed: {name}. Check internet and free space, then try again (downloads resume).'
    job = None
    return job_msg


def start_job(cmd, part, final, env=None):
    global job, job_msg
    job = {'p': subprocess.Popen(cmd, env=env), 'part': part, 'final': final}
    job_msg = ''


def job_running():
    return job is not None and job['p'].poll() is None


def install_model(r):
    if job_running():
        return {'ok': False, 'error': 'Another install is running.'}
    url = str(r.get('url', ''))
    name = str(r.get('name', '')) or os.path.basename(url.split('?')[0])
    if not re.fullmatch(r'https://\S+', url) or not re.fullmatch(r'[\w\-. ]+\.(safetensors|gguf|ckpt)', name):
        return {'ok': False, 'error': 'Need an https link and a file name ending in .safetensors, .gguf or .ckpt'}
    final = MODELS / name
    part = Path(str(final) + '.part')
    start_job(['curl', '-L', '-C', '-', '--retry', '5', '--fail', '-o', str(part), url], part, final)
    return {'ok': True}


def shrink_model(r):
    if job_running():
        return {'ok': False, 'error': 'Another install is running.'}
    src = MODELS / os.path.basename(str(r.get('name', '')))
    exe = find_exe('cpu')
    if not exe or not src.is_file():
        return {'ok': False, 'error': 'CPU engine or model missing.'}
    base = MODELS / (src.stem + '-q8')
    part = Path(str(base) + '.part.gguf')
    start_job([str(exe), '-M', 'convert', '-m', str(src), '-o', str(part), '--type', 'q8_0'],
              part, Path(str(base) + '.gguf'), run_env(exe))
    return {'ok': True}


def run_generation(req):
    backend = 'vulkan' if req.get('backend') == 'vulkan' else 'cpu'
    exe = find_exe(backend)
    if not exe:
        return {'ok': False, 'error': f'The {backend} engine is not installed. Run setup.sh again.'}

    mname = os.path.basename(str(req.get('model', '')))
    model = MODELS / mname
    if not mname or not model.is_file():
        return {'ok': False, 'error': 'Pick a model, or install one first.'}
    xl = bool(re.search(r'(?i)xl', mname))
    sd15 = not xl and not re.search(r'(?i)turbo|sd2|v2-', mname)
    vae = MODELS / 'vae-ft-mse.safetensors'
    taesd = MODELS / 'taesd.safetensors'
    lora_dir = MODELS / 'lora'

    w = clamp(to_int(req.get('width'), 512), 256, 1024)
    h = clamp(to_int(req.get('height'), 512), 256, 1024)
    w = round(w / 64) * 64
    h = round(h / 64) * 64
    steps = clamp(to_int(req.get('steps'), 4), 1, 50)
    cfg = max(1.0, min(15.0, to_float(req.get('cfg'), 1.5)))
    threads = clamp(to_int(req.get('threads'), 4), 1, 64)
    seed = to_int(req.get('seed'), -1)
    if seed < 0:
        seed = random.randint(1, 2147483646)

    mode = req.get('mode')
    fast = mode == 'fast' and sd15 and (lora_dir / 'lcm-lora-sdv1-5.safetensors').is_file()
    prompt = str(req.get('prompt', '')).replace('\n', ' ')
    if fast:
        prompt += ' <lora:lcm-lora-sdv1-5:1>'
    sampler = 'lcm' if fast else ('euler_a' if mode == 'turbo' else 'dpm++2m')

    name = f"img_{datetime.now():%Y%m%d_%H%M%S}_{seed}.png"
    out_file = OUT / name

    base = ['-m', str(model)]
    if sd15 and vae.is_file():
        base += ['--vae', str(vae)]
    if req.get('taesd') and not xl and taesd.is_file():
        base += ['--taesd', str(taesd)]
    if fast and lora_dir.is_dir():
        base += ['--lora-model-dir', str(lora_dir)]
    base += ['-p', prompt, '-n', str(req.get('negative', '')).replace('\n', ' '),
             '-H', str(h), '-W', str(w), '--steps', str(steps), '--cfg-scale', f'{cfg:g}',
             '--sampling-method', sampler, '-s', str(seed), '-t', str(threads), '-o', str(out_file)]
    if backend == 'vulkan':
        base.append('--vae-tiling')
        if req.get('vaecpu'):
            base.append('--vae-on-cpu')

    attempts = []
    if mode == 'quality':
        attempts.append(base + ['--scheduler', 'karras'])
    attempts.append(base)

    t0 = time.time()
    log = ''
    with gen_lock:
        for a in attempts:
            p = subprocess.run([str(exe)] + a, cwd=str(exe.parent), env=run_env(exe),
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors='replace')
            log = p.stdout.strip()
            if out_file.is_file() and p.returncode == 0:
                break
            if not re.search(r'(?i)scheduler', log):
                break
    secs = round(time.time() - t0, 1)
    tail = '\n'.join(log.splitlines()[-14:])
    if out_file.is_file():
        return {'ok': True, 'file': name, 'seconds': secs, 'seed': seed, 'log': tail}
    return {'ok': False, 'error': 'Generation failed. See log below.', 'log': tail}


class Handler(BaseHTTPRequestHandler):
    server_version = 'PortableSD'

    def log_message(self, fmt, *args):
        pass

    def send(self, code, ctype, body):
        self.send_response(code)
        self.send_header('Content-Type', ctype)
        self.send_header('Content-Length', str(len(body)))
        self.send_header('Cache-Control', 'no-store')
        self.end_headers()
        self.wfile.write(body)

    def send_json(self, obj, code=200):
        self.send(code, 'application/json; charset=utf-8', json.dumps(obj).encode())

    def host_ok(self):
        return self.headers.get('Host', '') in ALLOWED_HOSTS

    def do_GET(self):
        if not self.host_ok():
            return self.send(403, 'text/plain', b'forbidden')
        path = self.path.split('?')[0]
        if path in ('/', '/index.html'):
            return self.send(200, 'text/html; charset=utf-8', (ROOT / 'ui.html').read_bytes())
        if path == '/info':
            return self.send_json({'cpu': bool(find_exe('cpu')), 'vulkan': bool(find_exe('vulkan')),
                                   'models': list_models(), 'status': job_status(),
                                   'cores': os.cpu_count() or 4})
        if path.startswith('/outputs/'):
            f = OUT / os.path.basename(path)
            if f.is_file():
                return self.send(200, 'image/png', f.read_bytes())
        self.send(404, 'text/plain', b'not found')

    def do_POST(self):
        if not self.host_ok() or self.headers.get('Origin') not in ALLOWED_ORIGINS:
            return self.send_json({'ok': False, 'error': 'Blocked: request did not come from this app.'}, 403)
        try:
            n = int(self.headers.get('Content-Length', 0))
            req = json.loads(self.rfile.read(min(n, 1_000_000)) or b'{}')
            path = self.path.split('?')[0]
            if path == '/install':
                return self.send_json(install_model(req))
            if path == '/shrink':
                return self.send_json(shrink_model(req))
            if path == '/generate':
                print(f"[{datetime.now():%H:%M:%S}] generating ({req.get('backend')}, {req.get('mode')}, "
                      f"{req.get('width')}x{req.get('height')}, {req.get('steps')} steps)...", flush=True)
                res = run_generation(req)
                if not res['ok'] and req.get('backend') == 'vulkan' and find_exe('cpu'):
                    print('    GPU run failed, retrying on CPU...', flush=True)
                    req['backend'] = 'cpu'
                    res = run_generation(req)
                    if res['ok']:
                        res['note'] = 'GPU failed, this one ran on CPU'
                print('    -> ' + (f"done in {res['seconds']}s" if res['ok'] else 'failed'), flush=True)
                return self.send_json(res)
            self.send(404, 'text/plain', b'not found')
        except Exception as e:
            self.send_json({'ok': False, 'error': str(e)}, 500)


def main():
    try:
        srv = ThreadingHTTPServer(('127.0.0.1', PORT), Handler)
    except OSError as e:
        sys.exit(f'Could not start on port {PORT}. Is it already running? {e}')
    url = f'http://localhost:{PORT}/'
    print(f'Portable SD running at {url}  (press Ctrl+C to stop)')
    threading.Timer(0.8, lambda: webbrowser.open(url)).start()
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        print('\nStopped.')


if __name__ == '__main__':
    main()
