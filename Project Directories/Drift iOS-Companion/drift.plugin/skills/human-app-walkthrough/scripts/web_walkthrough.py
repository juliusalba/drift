#!/usr/bin/env python3
"""Generic web adapter for the human app walkthrough console."""

from __future__ import annotations

import argparse
import datetime as dt
import json
import os
import pathlib
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
import urllib.request

SCRIPT_DIR = pathlib.Path(__file__).resolve().parent
sys.dont_write_bytecode = True  # keep __pycache__ out of the installed plugin
sys.path.insert(0, str(SCRIPT_DIR))

from walkthrough_ui import DEFAULT_DIR, Store  # noqa: E402


def now_slug() -> str:
    return dt.datetime.now().strftime("%Y%m%d-%H%M%S")


def slugify(value: str) -> str:
    return re.sub(r"[^a-zA-Z0-9]+", "-", value.strip().lower()).strip("-") or "route"


def load_json(path: pathlib.Path, default: object) -> object:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError):
        return default


def package_scripts(repo: pathlib.Path) -> dict[str, str]:
    package = load_json(repo / "package.json", {})
    if isinstance(package, dict) and isinstance(package.get("scripts"), dict):
        return {str(k): str(v) for k, v in package["scripts"].items()}
    return {}


def infer_dev_command(repo: pathlib.Path, explicit: str | None) -> str:
    if explicit:
        return explicit
    scripts = package_scripts(repo)
    for script in ("dev", "start"):
        if script in scripts:
            package_manager = "npm"
            if (repo / "pnpm-lock.yaml").exists():
                package_manager = "pnpm"
            elif (repo / "yarn.lock").exists():
                package_manager = "yarn"
            return f"{package_manager} run {script}"
    return ""


def join_url(base_url: str, route: str) -> str:
    if route.startswith(("http://", "https://")):
        return route
    route = "/" + route.lstrip("/")
    return urllib.parse.urljoin(base_url.rstrip("/") + "/", route.lstrip("/"))


def http_probe(url: str, timeout: float = 3.0) -> tuple[int, str]:
    request = urllib.request.Request(url, headers={"User-Agent": "Drift-Web-Walkthrough/0.3"})
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            body = response.read(512).decode("utf-8", errors="replace")
            return int(response.status), body
    except urllib.error.HTTPError as exc:
        body = exc.read(512).decode("utf-8", errors="replace")
        return int(exc.code), body
    except Exception as exc:
        return 0, str(exc)


def wait_for_url(url: str, timeout: float) -> tuple[bool, int, str]:
    deadline = time.time() + timeout
    last_status = 0
    last_body = ""
    while time.time() < deadline:
        last_status, last_body = http_probe(url)
        if 200 <= last_status < 500:
            return True, last_status, last_body
        time.sleep(1)
    return False, last_status, last_body


def write_playwright_runner(path: pathlib.Path) -> None:
    path.write_text(
        r"""
const fs = require('fs');
let chromium;
try {
  chromium = require('playwright').chromium;
} catch (error) {
  console.error('Playwright could not be loaded from the project or the Drift runtime (' + (process.env.NODE_PATH || 'no NODE_PATH') + ').');
  process.exit(78);
}

const input = JSON.parse(fs.readFileSync(process.argv[2], 'utf8'));

(async () => {
  let browser;
  try {
    browser = await chromium.launch({ headless: true });
  } catch (bundledError) {
    // The bundled browser revision may not be downloaded; installed Chrome works too.
    browser = await chromium.launch({ headless: true, channel: 'chrome' });
  }
  const page = await browser.newPage({ viewport: input.viewport || { width: 1440, height: 1000 } });
  const events = [];
  let currentRoute = '';
  // Dev-server plumbing and requests cancelled by navigation are not bugs in the app.
  const NOISE = [/\/_next\/webpack-hmr/, /\/__nextjs_original-stack-frame/, /@vite\/client/, /__vite_ping/, /\/sockjs-node/, /\[HMR\]/, /\[Fast Refresh\]/, /Download the React DevTools/];
  const isNoise = (payload) => {
    const text = `${payload.text || ''} ${payload.url || ''}`;
    if (NOISE.some((re) => re.test(text))) return true;
    return payload.failure === 'net::ERR_ABORTED' || payload.failure === 'NS_BINDING_ABORTED';
  };
  const push = (type, payload) => {
    if (!isNoise(payload)) events.push({ type, route: currentRoute, ...payload });
  };

  page.on('console', message => {
    if (['error', 'warning'].includes(message.type())) {
      push('console', { level: message.type(), text: message.text() });
    }
  });
  page.on('pageerror', error => push('pageerror', { text: error.message }));
  page.on('requestfailed', request => {
    push('requestfailed', {
      url: request.url(),
      method: request.method(),
      failure: request.failure() ? request.failure().errorText : ''
    });
  });
  page.on('response', response => {
    if (response.status() >= 400) {
      push('http-error', { url: response.url(), status: response.status() });
    }
  });

  const result = { routes: [], events };
  for (const target of input.targets) {
    currentRoute = target.route;
    const started = Date.now();
    const routeResult = { url: target.url, route: target.route, status: 0, title: '', screenshot: '', error: '' };
    try {
      const response = await page.goto(target.url, { waitUntil: 'networkidle', timeout: input.timeoutMs || 30000 });
      routeResult.status = response ? response.status() : 0;
      routeResult.title = await page.title();
      if (input.settleMs) await page.waitForTimeout(input.settleMs);
      // Walk the page once so scroll-triggered reveals and lazy images render, then capture from the top.
      await page.evaluate(async () => {
        const step = Math.max(200, Math.floor(window.innerHeight * 0.8));
        const limit = Math.min(document.documentElement.scrollHeight, 20000);
        for (let y = 0; y < limit; y += step) {
          window.scrollTo(0, y);
          await new Promise((r) => setTimeout(r, 120));
        }
        window.scrollTo(0, 0);
      });
      await page.waitForTimeout(500);
      await page.screenshot({ path: target.screenshot, fullPage: true });
      routeResult.screenshot = target.screenshot;
    } catch (error) {
      routeResult.error = error.message;
    }
    routeResult.durationMs = Date.now() - started;
    result.routes.push(routeResult);
  }

  await browser.close();
  fs.writeFileSync(input.output, JSON.stringify(result, null, 2));
})().catch(error => {
  console.error(error.stack || error.message);
  process.exit(1);
});
""".strip()
        + "\n",
        encoding="utf-8",
    )


DRIFT_RUNTIME = pathlib.Path(os.environ.get("DRIFT_RUNTIME_DIR", pathlib.Path.home() / ".cache" / "drift" / "runtime"))


def project_has_playwright(repo: pathlib.Path) -> bool:
    for folder in [repo, *repo.parents]:
        if (folder / "node_modules" / "playwright" / "package.json").exists():
            return True
    return False


def ensure_playwright_runtime(repo: pathlib.Path) -> tuple[dict[str, str], str]:
    """Return env for the runner. Uses the project's Playwright if present, else Drift's own copy."""
    env = dict(os.environ)
    if project_has_playwright(repo):
        return env, ""
    modules = DRIFT_RUNTIME / "node_modules"
    if not (modules / "playwright" / "package.json").exists():
        DRIFT_RUNTIME.mkdir(parents=True, exist_ok=True)
        if not (DRIFT_RUNTIME / "package.json").exists():
            (DRIFT_RUNTIME / "package.json").write_text('{"name":"drift-runtime","private":true}\n', encoding="utf-8")
        print("Drift: installing Playwright into its runtime (first run only)...", file=sys.stderr)
        install = subprocess.run(
            ["npm", "install", "--no-audit", "--no-fund", "--silent", "playwright"],
            cwd=DRIFT_RUNTIME, text=True, capture_output=True, timeout=300,
        )
        if install.returncode != 0:
            return env, f"Could not install Playwright into {DRIFT_RUNTIME}: {(install.stderr or install.stdout).strip()[:800]}"
        # Download the matching headless browser. If this fails the runner falls back to installed Chrome.
        subprocess.run(
            ["node", str(modules / "playwright" / "cli.js"), "install", "chromium"],
            cwd=DRIFT_RUNTIME, text=True, capture_output=True, timeout=600,
        )
    env["NODE_PATH"] = os.pathsep.join(filter(None, [str(modules), env.get("NODE_PATH", "")]))
    return env, ""


def run_playwright(repo: pathlib.Path, base_url: str, routes: list[str], out_dir: pathlib.Path, timeout: int, settle: float = 0.0) -> tuple[dict, str]:
    out_dir.mkdir(parents=True, exist_ok=True)
    env, runtime_error = ensure_playwright_runtime(repo)
    if runtime_error:
        return {}, runtime_error
    with tempfile.TemporaryDirectory(prefix="drift-web-walkthrough-") as tmp:
        tmp_path = pathlib.Path(tmp)
        runner = tmp_path / "capture.js"
        config = tmp_path / "config.json"
        output = tmp_path / "result.json"
        write_playwright_runner(runner)
        targets = [
            {
                "route": route,
                "url": join_url(base_url, route),
                "screenshot": str(out_dir / f"{now_slug()}-{slugify(route)}.png"),
            }
            for route in routes
        ]
        config.write_text(
            json.dumps({"targets": targets, "output": str(output), "timeoutMs": timeout * 1000, "settleMs": int(settle * 1000)}, indent=2),
            encoding="utf-8",
        )
        result = subprocess.run(["node", str(runner), str(config)], cwd=repo, env=env, text=True, capture_output=True, timeout=timeout * max(1, len(routes)) + 20)
        if result.returncode != 0:
            return {}, (result.stderr or result.stdout or "").strip()
        return json.loads(output.read_text(encoding="utf-8")), ""


def start_server(repo: pathlib.Path, command: str, log_path: pathlib.Path) -> subprocess.Popen | None:
    if not command:
        return None
    log_path.parent.mkdir(parents=True, exist_ok=True)
    handle = log_path.open("w", encoding="utf-8")
    return subprocess.Popen(
        command,
        cwd=repo,
        shell=True,
        stdout=handle,
        stderr=subprocess.STDOUT,
        text=True,
        start_new_session=True,
    )


def finish_server(process: subprocess.Popen | None) -> None:
    if not process:
        return
    if process.poll() is None:
        # The dev command runs under a shell (npm -> node); stop the whole group, not just the shell,
        # so no half-stopped dev server keeps the project's build cache locked.
        import signal
        try:
            os.killpg(process.pid, signal.SIGTERM)
        except ProcessLookupError:
            return
        try:
            process.wait(timeout=8)
        except subprocess.TimeoutExpired:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Capture web app route evidence for Drift.")
    parser.add_argument("--repo", default=os.getcwd(), type=pathlib.Path)
    parser.add_argument("--app", default="")
    parser.add_argument("--url", default="http://127.0.0.1:3000")
    parser.add_argument("--dev-command", default="")
    parser.add_argument("--no-dev-server", action="store_true")
    parser.add_argument("--route", action="append")
    parser.add_argument("--data-dir", default=DEFAULT_DIR, type=pathlib.Path)
    parser.add_argument("--settle", type=float, default=2.0)
    parser.add_argument("--timeout", type=int, default=30)
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    repo = args.repo.expanduser().resolve()
    if not repo.exists():
        print(f"Repo not found: {repo}", file=sys.stderr)
        return 1

    routes = args.route or ["/"]
    args.data_dir = args.data_dir.expanduser()
    store = Store(args.data_dir)
    app = args.app or repo.name
    session = store.create(
        {
            "app": app,
            "target": args.url,
            "scope": "Web route walkthrough with screenshots, console, network, and HTTP diagnostics.",
        }
    )
    sid = session["id"]
    artifacts_dir = store.artifacts_dir(sid)
    local_capture_dir = artifacts_dir / "_captures"
    server_log = artifacts_dir / "dev-server.log"

    process = None
    try:
        command = "" if args.no_dev_server else infer_dev_command(repo, args.dev_command or None)
        if command:
            process = start_server(repo, command, server_log)
            store.append_event(
                sid,
                {
                    "type": "setup",
                    "screen": "Dev server",
                    "route": args.url,
                    "action": f"Start web app with `{command}`",
                    "expected": "The local web server becomes reachable.",
                    "actual": f"Process started. Logs: {server_log}",
                    "status": "running",
                    "logs": str(server_log),
                },
            )
        ready, status_code, body = wait_for_url(args.url, max(args.settle, 1.0) + args.timeout)
        store.append_event(
            sid,
            {
                "type": "setup",
                "screen": "Web app",
                "route": args.url,
                "action": "Probe web app root",
                "expected": "Root URL responds before route capture.",
                "actual": f"HTTP {status_code}: {body[:180]}",
                "status": "passed" if ready else "blocked",
                "network": f"GET {args.url} -> {status_code}",
            },
        )

        result, error = run_playwright(repo, args.url, routes, local_capture_dir, args.timeout, args.settle)
        if error:
            diagnostics_path = artifacts_dir / "web-walkthrough-diagnostics.txt"
            diagnostics_path.parent.mkdir(parents=True, exist_ok=True)
            diagnostics_path.write_text(error, encoding="utf-8")
            store.add_artifact(sid, {"path": str(diagnostics_path), "label": "web-walkthrough-diagnostics", "kind": "logs"})
            for route in routes:
                url = join_url(args.url, route)
                status, route_body = http_probe(url, timeout=min(args.timeout, 5))
                store.append_event(
                    sid,
                    {
                        "type": "route_probe",
                        "screen": route,
                        "route": url,
                        "action": "HTTP fallback route probe",
                        "expected": "Route responds and can be inspected by an IDE or browser harness.",
                        "actual": f"HTTP {status}: {route_body[:180]}",
                        "status": "passed" if 200 <= status < 400 else "needs-review",
                        "network": f"GET {url} -> {status}",
                        "logs": error,
                    },
                )
            summary = f"No screenshots: the browser capture failed, so only HTTP probes ran. Reason: {error[:300]}"
            session = store.finish(sid, {"status": "needs-review", "summary": summary})
        else:
            diagnostics = result.get("events", [])
            diagnostics_path = artifacts_dir / "web-diagnostics.json"
            diagnostics_path.parent.mkdir(parents=True, exist_ok=True)
            diagnostics_path.write_text(json.dumps(diagnostics, indent=2), encoding="utf-8")
            store.add_artifact(sid, {"path": str(diagnostics_path), "label": "web-diagnostics", "kind": "logs"})
            if server_log.exists():
                store.add_artifact(sid, {"path": str(server_log), "label": "dev-server", "kind": "logs"})
            for route_result in result.get("routes", []):
                screenshot = str(route_result.get("screenshot") or "")
                if screenshot and pathlib.Path(screenshot).exists():
                    store.add_artifact(sid, {"path": screenshot, "label": f"web-{route_result.get('route', '/')}", "kind": "screenshot"})
                status = int(route_result.get("status") or 0)
                route_key = route_result.get("route")
                route_events = [event for event in diagnostics if event.get("route") == route_key]
                route_errors = [event for event in route_events if event.get("type") in {"pageerror", "requestfailed", "http-error"} or event.get("level") == "error"]
                store.append_event(
                    sid,
                    {
                        "type": "screen_capture",
                        "screen": str(route_result.get("route") or ""),
                        "route": str(route_result.get("url") or ""),
                        "action": "Open route and capture screenshot",
                        "expected": "Route renders without page, console, or network failures.",
                        "actual": f"HTTP {status}; title `{route_result.get('title', '')}`; screenshot `{screenshot}`",
                        "status": "needs-review" if route_errors or status >= 400 or route_result.get("error") else "passed",
                        "evidence": screenshot,
                        "console": json.dumps([e for e in route_events if e.get("type") in {"console", "pageerror"}])[:4000],
                        "network": json.dumps([e for e in route_events if e.get("type") in {"requestfailed", "http-error"}])[:4000],
                    },
                )
            has_errors = any(e.get("type") != "console" or e.get("level") == "error" for e in diagnostics)
            final_status = "needs-review" if has_errors else "completed"
            session = store.finish(
                sid,
                {
                    "status": final_status,
                    "summary": f"Captured {len(result.get('routes', []))} web routes with {len(diagnostics)} console/network diagnostic events.",
                },
            )

        print(
            json.dumps(
                {
                    "id": sid,
                    "status": session.get("status"),
                    "markdown": str(args.data_dir / f"{sid}.md"),
                    "problems": str(args.data_dir / f"{sid}.problems.json"),
                    "artifacts": str(args.data_dir / f"{sid}-artifacts"),
                },
                indent=2,
            )
        )
        return 0
    except Exception as exc:
        store.append_event(
            sid,
            {
                "type": "error_detected",
                "screen": "Web walkthrough",
                "route": args.url,
                "action": "Run web walkthrough",
                "expected": "Routes are captured or degraded to HTTP diagnostics.",
                "actual": str(exc),
                "status": "failed",
                "severity": "P1",
                "recommendation": "Verify the dev command, URL, and Playwright/browser install for screenshot capture.",
            },
        )
        store.finish(sid, {"status": "failed", "summary": str(exc)})
        print(str(exc), file=sys.stderr)
        return 2
    finally:
        finish_server(process)


if __name__ == "__main__":
    raise SystemExit(main())
