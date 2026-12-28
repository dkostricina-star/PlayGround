#!/usr/bin/env bash
set -euo pipefail

PROJECT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$PROJECT_DIR"
PORT="${PORT:-3000}"
[[ "$PORT" =~ ^[0-9]+$ ]] && (( PORT > 0 && PORT < 65536 )) || { echo 'PORT must be between 1 and 65535.' >&2; exit 1; }
export PORT

BUILD_DIR="$PROJECT_DIR/dist"
if [[ -f "$PROJECT_DIR/package.json" ]]; then
  if [[ -f "$PROJECT_DIR/package-lock.json" ]]; then
    /usr/bin/time -p npm ci --no-audit --no-fund
  else
    /usr/bin/time -p npm install --no-audit --no-fund
  fi
  if /usr/bin/time -p node -e "const p=require('./package.json'); process.exit(p.scripts?.build ? 0 : 1)"; then
    /usr/bin/time -p npm run build
  fi
  [[ -f "$BUILD_DIR/index.html" ]] || { echo "Build did not create $BUILD_DIR/index.html." >&2; exit 1; }
elif [[ -f "$PROJECT_DIR/index.html" ]]; then
  /usr/bin/time -p mkdir -p "$BUILD_DIR"
  shopt -s dotglob nullglob
  for entry in "$PROJECT_DIR"/*; do
    name="${entry##*/}"
    case "$name" in
      .git|.agents|.github|.omgithub|.omgithub-runtime|.opencode-web|node_modules|dist) continue ;;
    esac
    /usr/bin/time -p cp -a "$entry" "$BUILD_DIR/"
  done
else
  echo 'No project source was found: expected package.json with a build script or index.html.' >&2
  exit 1
fi

META_DIR="${OPENCODE_WEB_DIR:-/home/runner/work/_temp/omgithub-web}"
/usr/bin/time -p mkdir -p "$META_DIR"
/usr/bin/time -p node --input-type=module - "$PROJECT_DIR" "$BUILD_DIR" "$META_DIR/deployment-output.json" <<'NODE'
import { writeFileSync } from 'node:fs'
import { isAbsolute, relative, resolve, sep } from 'node:path'
const [project, directory, output] = process.argv.slice(2)
const projectPath = resolve(project)
const directoryPath = resolve(directory)
const rel = relative(projectPath, directoryPath)
if (!isAbsolute(directoryPath) || rel === '..' || rel.startsWith(`..${sep}`)) {
  throw new Error('Built static directory must be inside PROJECT_DIR.')
}
writeFileSync(output, JSON.stringify({ project: projectPath, directory: directoryPath }))
NODE

/usr/bin/time -p node --input-type=module - "$BUILD_DIR" "$PORT" <<'NODE'
import { createReadStream, statSync } from 'node:fs'
import { createServer } from 'node:http'
import { extname, resolve, sep } from 'node:path'
const root = resolve(process.argv[2])
const port = Number(process.argv[3])
const mime = {
  '.html': 'text/html; charset=utf-8', '.css': 'text/css; charset=utf-8',
  '.js': 'text/javascript; charset=utf-8', '.mjs': 'text/javascript; charset=utf-8',
  '.json': 'application/json; charset=utf-8', '.svg': 'image/svg+xml',
  '.png': 'image/png', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg',
  '.webp': 'image/webp', '.glb': 'model/gltf-binary', '.wasm': 'application/wasm'
}
const server = createServer((request, response) => {
  let pathname
  try { pathname = decodeURIComponent(new URL(request.url, 'http://localhost').pathname) }
  catch { response.writeHead(400).end('Bad request'); return }
  const target = resolve(root, `.${pathname}`)
  if (target !== root && !target.startsWith(root + sep)) { response.writeHead(403).end('Forbidden'); return }
  let file = target
  try { if (statSync(file).isDirectory()) file = resolve(file, 'index.html') }
  catch { file = resolve(root, 'index.html') }
  if (!file.startsWith(root + sep)) { response.writeHead(403).end('Forbidden'); return }
  try {
    const info = statSync(file)
    if (!info.isFile()) throw new Error('not a file')
    response.writeHead(200, { 'content-type': mime[extname(file).toLowerCase()] || 'application/octet-stream', 'cache-control': 'no-cache' })
    createReadStream(file).pipe(response)
  } catch { response.writeHead(404).end('Not found') }
})
server.listen(port, '0.0.0.0', () => console.log(`Static preview serving ${root} on port ${port}`))
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => server.close(() => process.exit(0)))
NODE
