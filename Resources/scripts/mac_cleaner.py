#!/usr/bin/env python3
"""
macOS Junk Cleaner (APFS-aware, SIP/TCC-safe, White-box CLI for Antigravity Agent Skill).

Design principles:
- Zero external dependencies (Python 3.9+ stdlib only)
- Read-only by default (`overview` / `scan`)
- Physical block accounting (`st_blocks * 512`), hardlink inode deduplication,
  and `UF_DATALESS` (0x40000000) cloud placeholder immunity
- Hardcoded L4 forbidden guardrails + persistent user whitelist
- Manifest-bound execution: `clean` only executes L1/L2 items from `last_scan.json`
- Reversible by default (`--mode trash`) with audit trail (`audit.jsonl`)
"""

from __future__ import annotations

import argparse
import contextlib
import datetime as dt
import errno
import fcntl
import fnmatch
import json
import os
import plistlib
import shutil
import signal
import stat
import subprocess
import sys
import tempfile
import time
from dataclasses import asdict, dataclass, field
from pathlib import Path
from typing import Dict, Iterable, List, Optional, Sequence, Set, Tuple

# macOS APFS UF_DATALESS flag (cloud placeholder, 0 physical bytes local)
UF_DATALESS = 0x40000000

HOME = Path.home().resolve()
CONFIG_DIR = HOME / ".config" / "macos-cleaner-skill"
WHITELIST_FILE = CONFIG_DIR / "whitelist"
WHITELIST_JSON_FILE = CONFIG_DIR / "whitelist.json"
MANIFEST_FILE = CONFIG_DIR / "last_scan.json"
AUDIT_FILE = CONFIG_DIR / "audit.jsonl"
LOCK_FILE = CONFIG_DIR / "cleaner.lock"
GUARD_CONFIG_FILE = CONFIG_DIR / "guard_config.json"
GUARD_STATE_FILE = CONFIG_DIR / "guard_state.json"
GUARD_MUTE_FILE = CONFIG_DIR / "guard_mute_until"
GUARD_GATE_BIN = CONFIG_DIR / "bin" / "disk_guard_gate"
GUARD_LOG_FILE = CONFIG_DIR / "guard.log"
GUARD_UI_APP = Path("/Applications/内存守护.app")
GUARD_UI_BIN = GUARD_UI_APP / "Contents" / "MacOS" / "MemoryGuard"
BUNDLED_GUARD_GATE_BIN = GUARD_UI_APP / "Contents" / "MacOS" / "disk_guard_gate"
GUARD_PLIST_LABEL = "com.funning0423.memory-guard.disk-guard"
GUARD_PLIST_PATH = HOME / "Library" / "LaunchAgents" / f"{GUARD_PLIST_LABEL}.plist"
TRASH_DIR = HOME / ".Trash"
MANIFEST_MAX_AGE_SEC = 3600

# Hardcoded L4 forbidden exact roots (cannot be deleted themselves)
FORBIDDEN_EXACT_PATHS: Set[str] = {
    "/",
    "/System",
    "/Library",
    "/Library/Apple",
    "/Applications",
    "/Users",
    "/usr",
    "/bin",
    "/sbin",
    "/etc",
    "/var",
    "/private",
    "/private/var",
    "/private/var/db",
    str(HOME),
    str(HOME / "Desktop"),
    str(HOME / "Documents"),
    str(HOME / "Downloads"),
    str(HOME / "Movies"),
    str(HOME / "Music"),
    str(HOME / "Pictures"),
    str(HOME / "Library"),
    str(HOME / "Library" / "Caches"),
    str(HOME / "Library" / "Application Support"),
    str(HOME / "Library" / "Preferences"),
    str(HOME / "Library" / "Containers"),
    str(HOME / "Library" / "Group Containers"),
    str(HOME / "Library" / "Logs"),
    str(HOME / "Library" / "Developer"),
    str(HOME / "Library" / "Developer" / "Xcode"),
}

# Hardcoded L4 forbidden subtrees (neither the path nor anything inside it may be deleted)
FORBIDDEN_SUBTREES: Tuple[str, ...] = (
    "/System",
    "/Library/Apple",
    "/usr/bin",
    "/usr/lib",
    "/usr/sbin",
    "/bin",
    "/sbin",
    "/private/var/db",
    "/Applications/Orca.app",
    str(HOME / "Desktop"),
    str(HOME / "Pictures"),
    str(HOME / "Movies"),
    str(HOME / "Music"),
    str(HOME / "orca"),
    str(HOME / "Documents" / "orca-ui"),
    str(HOME / "Library" / "Application Support" / "orca"),
    str(HOME / ".cache" / "orca-node-runtime"),
    str(HOME / "Library" / "Mobile Documents"),
    str(HOME / "Library" / "CloudStorage"),
    str(HOME / "Library" / "Caches" / "CloudKit"),
    str(HOME / "Library" / "Keychains"),
    str(HOME / "Library" / "Mail"),
    str(HOME / "Library" / "Messages"),
    str(HOME / "Library" / "Group Containers"),
    str(HOME / ".ssh"),
    str(HOME / ".gnupg"),
    str(HOME / ".aws"),
    str(HOME / ".kube"),
    str(HOME / ".gemini"),
    str(HOME / ".config"),
)

# Path component tokens that must never be touched
FORBIDDEN_PATH_TOKENS: Tuple[str, ...] = (
    ".git",
    "com.apple.bird",
    "db_storage",
    "Local Storage",
    "Session Storage",
    "IndexedDB",
    "Cookies",
    "Login Data",
    "Bookmarks",
    "Keychain",
)

# Critical Apple caches inside ~/Library/Caches that must be excluded from automated sweeps
EXCLUDED_USER_CACHE_PREFIXES: Tuple[str, ...] = (
    "CloudKit",
    "com.apple.bird",
    "com.apple.cloudd",
    "com.apple.icloud",
    "com.apple.iCloudHelper",
    "com.apple.nsurlsessiond",
    "com.apple.HomeKit",
    "com.apple.AppleMediaServices",
    "com.apple.accountsd",
    "com.apple.akd",
    "com.apple.security",
    "com.apple.TCC",
    "FamilyCircle",
    "GeoServices",
    "PassKit",
    "com.apple.siri",
    "com.apple.Spotlight",
    "com.apple.helpd",
)

ELECTRON_SAFE_CACHE_SUBDIRS: Tuple[str, ...] = (
    "Cache",
    "Code Cache",
    "CodeCache",
    "GPUCache",
    "GPUPersistentCache",
    "DawnCache",
    "DawnWebGPUCache",
    "DawnGraphiteCache",
    "GrShaderCache",
    "ShaderCache",
    "GraphiteDawnCache",
    "Service Worker/CacheStorage",
    "Service Worker/ScriptCache",
    "component_crx_cache",
    "optimization_guide_model_store",
    "WasmTtsEngine",
    "gecko_cache",
    "Crashpad/completed",
)


@dataclass
class ScanItem:
    id: str
    category: str
    tier: str  # L1 | L2 | L3
    title: str
    size_bytes: int
    action_type: str  # path_contents | path_item | native_cmd | advisory
    target_path: Optional[str] = None
    command: Optional[List[str]] = None
    running: bool = False
    running_matches: List[str] = field(default_factory=list)
    note: str = ""
    dataless_skipped: int = 0
    strict_running_guard: bool = False
    quick_eligible: bool = True


def format_bytes(num: int) -> str:
    if num < 0:
        return f"-{format_bytes(-num)}"
    units = ["B", "KB", "MB", "GB", "TB"]
    val = float(num)
    for unit in units:
        if val < 1024.0 or unit == units[-1]:
            if unit in ("B", "KB"):
                return f"{val:.0f} {unit}"
            return f"{val:.2f} {unit}"
        val /= 1024.0
    return f"{num} B"


_CLI_LANG_OVERRIDE: Optional[str] = None
_CACHED_SYSTEM_LANG: Optional[str] = None
ALLOWED_DOCUMENTS_ARTIFACT_DIRS: Set[str] = {"node_modules", ".next", "target", ".venv"}


def set_cli_language(lang: Optional[str]) -> None:
    global _CLI_LANG_OVERRIDE
    _CLI_LANG_OVERRIDE = lang


def resolve_active_lang() -> str:
    global _CACHED_SYSTEM_LANG
    cand = (_CLI_LANG_OVERRIDE or "").strip().lower()
    if not cand or cand == "auto":
        if GUARD_CONFIG_FILE.exists():
            try:
                raw = json.loads(GUARD_CONFIG_FILE.read_text(encoding="utf-8"))
                if isinstance(raw, dict):
                    cand = str(raw.get("language", "")).strip().lower()
            except Exception:
                pass
    if cand in ("en", "en-us", "en_us", "english"):
        return "en"
    if cand.startswith("zh"):
        return "zh"
    if _CACHED_SYSTEM_LANG is not None:
        return _CACHED_SYSTEM_LANG
    env_lang = (os.environ.get("LC_ALL") or os.environ.get("LANG") or "").lower()
    if env_lang.startswith("zh"):
        _CACHED_SYSTEM_LANG = "zh"
        return "zh"
    if env_lang.startswith("en"):
        _CACHED_SYSTEM_LANG = "en"
        return "en"
    try:
        proc = subprocess.run(
            ["/usr/bin/defaults", "read", "-g", "AppleLanguages"],
            capture_output=True, text=True, timeout=2, check=False,
        )
        for line in proc.stdout.splitlines():
            s = line.strip().strip('",() ').lower()
            if not s:
                continue
            _CACHED_SYSTEM_LANG = "zh" if s.startswith("zh") else "en"
            return _CACHED_SYSTEM_LANG
    except Exception:
        pass
    _CACHED_SYSTEM_LANG = "zh"
    return "zh"


def _t(zh: str, en: str) -> str:
    return en if resolve_active_lang() == "en" else zh


def ensure_config_dir() -> None:
    CONFIG_DIR.mkdir(parents=True, exist_ok=True)
    try:
        os.chmod(CONFIG_DIR, 0o700)
    except OSError:
        pass
    if not LOCK_FILE.exists():
        try:
            fd = os.open(str(LOCK_FILE), os.O_CREAT | os.O_RDWR, 0o600)
            os.close(fd)
        except OSError:
            pass


def atomic_write_text(path: Path, content: str, mode: int = 0o600, inplace_fallback: bool = True) -> bool:
    """Crash-safe & ENOSPC-resilient file writer. Never leaves 0-byte truncated config on disk full."""
    ensure_config_dir()
    path.parent.mkdir(parents=True, exist_ok=True)
    data = content.encode("utf-8")
    tmp_path: Optional[str] = None
    try:
        fd, tmp_path = tempfile.mkstemp(prefix=f".{path.name}.", dir=str(path.parent))
        try:
            os.fchmod(fd, mode)
        except OSError:
            pass
        view = memoryview(data)
        written = 0
        while written < len(data):
            written += os.write(fd, view[written:])
        os.fsync(fd)
        os.close(fd)
        os.replace(tmp_path, str(path))
        return True
    except OSError as exc:
        if tmp_path:
            try:
                os.unlink(tmp_path)
            except OSError:
                pass
        if inplace_fallback and exc.errno == errno.ENOSPC and path.exists() and not path.is_symlink():
            try:
                fd2 = os.open(str(path), os.O_RDWR | os.O_NOFOLLOW)
                os.lseek(fd2, 0, os.SEEK_SET)
                os.write(fd2, data)
                os.ftruncate(fd2, len(data))
                os.fsync(fd2)
                os.close(fd2)
                return True
            except OSError:
                pass
        return False


@contextlib.contextmanager
def acquire_cleaner_lock() -> Iterable[bool]:
    """Non-blocking file lock preventing concurrent manual and background cleanups."""
    fd = try_acquire_lock_fd()
    try:
        yield fd is not None
    finally:
        release_lock_fd(fd)


def try_acquire_lock_fd() -> Optional[int]:
    ensure_config_dir()
    fd = os.open(str(LOCK_FILE), os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return fd
    except BlockingIOError:
        os.close(fd)
        return None


def release_lock_fd(fd: Optional[int]) -> None:
    if fd is None:
        return
    try:
        fcntl.flock(fd, fcntl.LOCK_UN)
    except OSError:
        pass
    try:
        os.close(fd)
    except OSError:
        pass


def load_whitelist() -> List[str]:
    entries: List[str] = []
    if WHITELIST_FILE.exists():
        try:
            for raw in WHITELIST_FILE.read_text(encoding="utf-8").splitlines():
                line = raw.strip()
                if not line or line.startswith("#"):
                    continue
                entries.append(line)
        except OSError:
            pass
    if WHITELIST_JSON_FILE.exists():
        try:
            obj = json.loads(WHITELIST_JSON_FILE.read_text(encoding="utf-8"))
            if isinstance(obj, dict):
                raw_list = obj.get("protected_paths", [])
            elif isinstance(obj, list):
                raw_list = obj
            else:
                raw_list = []
            for item in raw_list:
                if isinstance(item, str) and item.strip():
                    entries.append(item.strip())
        except Exception:
            pass
    return list(dict.fromkeys(entries))


def save_whitelist(entries: List[str]) -> None:
    ensure_config_dir()
    header = (
        "# macos-junk-cleaner whitelist (one path or glob pattern per line)\n"
        "# Supports ~ expansion and fnmatch wildcards (*, ?)\n"
    )
    unique = sorted(dict.fromkeys(e.strip() for e in entries if e and e.strip()))
    atomic_write_text(WHITELIST_FILE, header + "\n".join(unique) + ("\n" if unique else ""))
    atomic_write_text(
        WHITELIST_JSON_FILE,
        json.dumps({"protected_paths": unique}, indent=2, ensure_ascii=False) + "\n",
    )


def is_whitelisted(path: str, whitelist: Sequence[str]) -> bool:
    real = os.path.realpath(os.path.expanduser(path))
    for pattern in whitelist:
        expanded = os.path.expanduser(pattern)
        expanded_real = os.path.realpath(expanded) if not any(c in expanded for c in "*?[]") else expanded
        if fnmatch.fnmatch(real, expanded_real) or real == expanded_real or real.startswith(expanded_real.rstrip("/") + "/"):
            return True
    return False


def is_forbidden_path(path: str, allow_trash_root: bool = False) -> Tuple[bool, str]:
    """Hardcoded L4 safety check on canonical realpath."""
    if not path:
        return True, "empty path"
    expanded = os.path.expanduser(path)
    real = os.path.realpath(expanded)

    if allow_trash_root and real == str(TRASH_DIR):
        return False, ""

    if real in FORBIDDEN_EXACT_PATHS:
        return True, f"protected root path: {real}"

    for subtree in FORBIDDEN_SUBTREES:
        sub_real = os.path.realpath(subtree)
        if real == sub_real or real.startswith(sub_real.rstrip("/") + "/"):
            return True, f"inside protected subtree: {sub_real}"

    parts = Path(real).parts
    for token in FORBIDDEN_PATH_TOKENS:
        if token in parts:
            return True, f"contains protected component: {token}"

    docs_real = os.path.realpath(str(HOME / "Documents"))
    if real.startswith(docs_real.rstrip("/") + "/"):
        rel_parts = Path(real[len(docs_real.rstrip("/")) + 1:]).parts
        if not any(part in ALLOWED_DOCUMENTS_ARTIFACT_DIRS for part in rel_parts):
            return True, f"inside protected user Documents directory: {real}"

    return False, ""


def is_dataless(st: os.stat_result) -> bool:
    flags = getattr(st, "st_flags", 0)
    return bool(flags & UF_DATALESS)


def calc_path_size(
    path: Path,
    permission_errors: Optional[List[str]] = None,
    max_depth: int = 30,
) -> Tuple[int, int]:
    """
    Calculate real APFS physical allocated bytes (`st_blocks * 512`),
    deduplicating hardlinks by `(st_dev, st_ino)` and skipping `UF_DATALESS` files.
    Returns (bytes, dataless_count).
    """
    seen_inodes: Set[Tuple[int, int]] = set()
    total_bytes = 0
    dataless_count = 0

    try:
        st = os.lstat(path)
    except PermissionError:
        if permission_errors is not None:
            permission_errors.append(str(path))
        return 0, 0
    except OSError:
        return 0, 0

    if stat.S_ISLNK(st.st_mode):
        return 0, 0
    if is_dataless(st):
        return 0, 1
    if not stat.S_ISDIR(st.st_mode):
        return int(st.st_blocks) * 512, 0

    stack: List[Tuple[str, int]] = [(str(path), 0)]
    while stack:
        current, depth = stack.pop()
        if depth > max_depth:
            continue
        try:
            with os.scandir(current) as it:
                for entry in it:
                    try:
                        est = entry.stat(follow_symlinks=False)
                    except PermissionError:
                        if permission_errors is not None:
                            permission_errors.append(entry.path)
                        continue
                    except OSError:
                        continue

                    if stat.S_ISLNK(est.st_mode):
                        continue
                    if is_dataless(est):
                        dataless_count += 1
                        continue
                    if stat.S_ISDIR(est.st_mode):
                        stack.append((entry.path, depth + 1))
                    else:
                        inode_key = (est.st_dev, est.st_ino)
                        if inode_key in seen_inodes:
                            continue
                        seen_inodes.add(inode_key)
                        total_bytes += int(est.st_blocks) * 512
        except PermissionError:
            if permission_errors is not None:
                permission_errors.append(current)
        except OSError:
            continue

    return total_bytes, dataless_count


def run_cmd_capture(cmd: Sequence[str], timeout: int = 15) -> Tuple[int, str, str]:
    try:
        proc = subprocess.run(
            list(cmd),
            capture_output=True,
            text=True,
            timeout=timeout,
            check=False,
        )
        return proc.returncode, proc.stdout.strip(), proc.stderr.strip()
    except FileNotFoundError:
        return 127, "", "command not found"
    except subprocess.TimeoutExpired:
        return 124, "", "command timed out"
    except Exception as exc:
        return 1, "", str(exc)


def get_running_processes() -> List[str]:
    """Return lowercase process command paths/names currently running."""
    rc, out, _ = run_cmd_capture(["/bin/ps", "-axo", "comm="], timeout=5)
    if rc != 0:
        return []
    procs: List[str] = []
    for line in out.splitlines():
        s = line.strip()
        if s:
            procs.append(s.lower())
    return procs


def match_running_app(keywords: Sequence[str], running_procs: Sequence[str]) -> List[str]:
    matches: Set[str] = set()
    cleaned_keys = [k.lower() for k in keywords if k and len(k) >= 3]
    for key in cleaned_keys:
        for proc in running_procs:
            base = os.path.basename(proc)
            if key == base or f"/{key}.app/" in proc or (len(key) >= 5 and key in base):
                matches.add(os.path.basename(proc))
                if len(matches) >= 3:
                    break
    return sorted(matches)


def get_disk_stats(mount_point: str = "/") -> Dict[str, object]:
    st = os.statvfs(mount_point)
    total = st.f_blocks * st.f_frsize
    avail = st.f_bavail * st.f_frsize
    free = st.f_bfree * st.f_frsize
    used = total - free
    info: Dict[str, object] = {
        "mount_point": mount_point,
        "total_bytes": total,
        "available_bytes": avail,
        "used_approx_bytes": used,
        "used_percent": round((1.0 - (avail / total)) * 100.0, 1) if total > 0 else 0.0,
    }
    # Check macOS Finder/APFS purgeable hint via diskutil apfs list (best effort)
    rc, out, _ = run_cmd_capture(["/usr/sbin/diskutil", "info", "-plist", "/"], timeout=8)
    if rc == 0 and out:
        try:
            pl = plistlib.loads(out.encode("utf-8"))
            if "APFSContainerFree" in pl:
                info["apfs_container_free_bytes"] = int(pl["APFSContainerFree"])
            if "APFSContainerSize" in pl:
                info["apfs_container_size_bytes"] = int(pl["APFSContainerSize"])
            if "VolumeName" in pl:
                info["volume_name"] = str(pl["VolumeName"])
        except Exception:
            pass
    return info


def get_macos_info() -> Dict[str, str]:
    _, ver, _ = run_cmd_capture(["/usr/bin/sw_vers", "-productVersion"])
    _, build, _ = run_cmd_capture(["/usr/bin/sw_vers", "-buildVersion"])
    _, arch, _ = run_cmd_capture(["/usr/bin/uname", "-m"])
    return {
        "product_version": ver or "unknown",
        "build_version": build or "unknown",
        "arch": arch or "unknown",
    }


def list_apfs_snapshots() -> List[str]:
    rc, out, _ = run_cmd_capture(["/usr/bin/tmutil", "listlocalsnapshots", "/"], timeout=10)
    if rc != 0 or not out:
        return []
    snaps: List[str] = []
    for line in out.splitlines():
        s = line.strip()
        if s.startswith("com.apple.") or "TimeMachine" in s or "apfs" in s.lower():
            snaps.append(s)
    return snaps


def get_installed_apps_metadata() -> Tuple[Set[str], Set[str]]:
    """Collect installed Bundle IDs and normalized app names for orphan detection."""
    bundle_ids: Set[str] = set()
    app_names: Set[str] = set()
    app_dirs = [Path("/Applications"), HOME / "Applications", Path("/System/Applications")]
    for root in app_dirs:
        if not root.exists():
            continue
        try:
            for item in root.iterdir():
                if item.suffix != ".app":
                    continue
                app_names.add(item.stem.lower())
                plist_path = item / "Contents" / "Info.plist"
                if plist_path.exists():
                    try:
                        with plist_path.open("rb") as f:
                            pl = plistlib.load(f)
                        bid = pl.get("CFBundleIdentifier")
                        if isinstance(bid, str) and bid:
                            bundle_ids.add(bid.lower())
                        for key in ("CFBundleName", "CFBundleDisplayName", "CFBundleExecutable"):
                            bname = pl.get(key)
                            if isinstance(bname, str) and bname:
                                app_names.add(bname.lower())
                    except Exception:
                        pass
        except OSError:
            continue
    return bundle_ids, app_names


def extract_app_keywords_from_cache_name(name: str) -> List[str]:
    low = name.lower()
    parts = [p for p in low.replace("-", ".").replace("_", ".").split(".") if p not in ("com", "org", "net", "io", "app", "mac", "macos", "helper", "client", "desktop")]
    keys = [low]
    keys.extend(parts[-2:])
    return [k for k in dict.fromkeys(keys) if len(k) >= 3]


# ---------------------------------------------------------------------------
# Category Scanners
# ---------------------------------------------------------------------------

def scan_user_caches(
    min_bytes: int,
    running_procs: Sequence[str],
    whitelist: Sequence[str],
    perm_errors: List[str],
    include_containers: bool = True,
) -> List[ScanItem]:
    items: List[ScanItem] = []
    caches_root = HOME / "Library" / "Caches"
    if not caches_root.exists():
        return items

    idx = 0
    try:
        entries = list(caches_root.iterdir())
    except PermissionError:
        perm_errors.append(str(caches_root))
        return items

    for entry in entries:
        name = entry.name
        if any(name.lower().startswith(pref.lower()) for pref in EXCLUDED_USER_CACHE_PREFIXES):
            continue
        # Dedicated categories handle these with specialized rules/warnings
        if name in ("Google", "ms-playwright", "pip", "uv", "go-build", "Homebrew") or "wechat" in name.lower() or "lark" in name.lower():
            continue
        if is_whitelisted(str(entry), whitelist):
            continue
        forbidden, _ = is_forbidden_path(str(entry))
        if forbidden:
            continue

        size_b, dl = calc_path_size(entry, perm_errors)
        if size_b < min_bytes:
            continue

        keywords = extract_app_keywords_from_cache_name(name)
        running_matches = match_running_app(keywords, running_procs)
        is_running = bool(running_matches)
        idx += 1
        items.append(
            ScanItem(
                id=f"cache_{idx:02d}",
                category="caches",
                tier="L2" if is_running else "L1",
                title=f"User Cache: {name}",
                size_bytes=size_b,
                action_type="path_contents" if entry.is_dir() else "path_item",
                target_path=str(entry),
                running=is_running,
                running_matches=running_matches,
                note="App appears running; quit before cleaning" if is_running else "Regenerable user cache",
                dataless_skipped=dl,
            )
        )

    # Sandboxed third-party app caches: ~/Library/Containers/<BundleID>/Data/Library/Caches
    # Strictly excludes com.apple.* system containers and only targets the inner Caches subdir.
    containers_root = HOME / "Library" / "Containers"
    if include_containers and containers_root.exists():
        c_idx = 0
        try:
            for c_entry in containers_root.iterdir():
                if not c_entry.is_dir() or c_entry.name.startswith("com.apple."):
                    continue
                inner_cache = c_entry / "Data" / "Library" / "Caches"
                if not inner_cache.exists() or not inner_cache.is_dir():
                    continue
                if is_whitelisted(str(inner_cache), whitelist):
                    continue
                forbidden, _ = is_forbidden_path(str(inner_cache))
                if forbidden:
                    continue
                size_b, dl = calc_path_size(inner_cache, perm_errors)
                if size_b < min_bytes:
                    continue
                keywords = extract_app_keywords_from_cache_name(c_entry.name)
                running_matches = match_running_app(keywords, running_procs)
                is_running = bool(running_matches)
                c_idx += 1
                items.append(
                    ScanItem(
                        id=f"container_cache_{c_idx:02d}",
                        category="caches",
                        tier="L2",
                        title=f"Sandbox Cache: {c_entry.name}",
                        size_bytes=size_b,
                        action_type="path_contents",
                        target_path=str(inner_cache),
                        running=is_running,
                        running_matches=running_matches,
                        note="Sandboxed app inner Data/Library/Caches only" + ("; app is running" if is_running else ""),
                        dataless_skipped=dl,
                    )
                )
        except PermissionError:
            perm_errors.append(str(containers_root))

    return items


def scan_logs(
    min_bytes: int,
    whitelist: Sequence[str],
    perm_errors: List[str],
) -> List[ScanItem]:
    items: List[ScanItem] = []
    targets = [
        ("log_user", "User Application Logs (~/Library/Logs)", HOME / "Library" / "Logs"),
        ("log_diag", "Crash & Diagnostic Reports", HOME / "Library" / "Logs" / "DiagnosticReports"),
    ]
    # Avoid double-counting DiagnosticReports inside ~/Library/Logs
    diag_path = HOME / "Library" / "Logs" / "DiagnosticReports"
    diag_size = 0
    if diag_path.exists() and not is_whitelisted(str(diag_path), whitelist):
        diag_size, diag_dl = calc_path_size(diag_path, perm_errors)
        if diag_size >= min_bytes:
            items.append(
                ScanItem(
                    id="log_diag",
                    category="logs",
                    tier="L1",
                    title="Crash & Diagnostic Reports",
                    size_bytes=diag_size,
                    action_type="path_contents",
                    target_path=str(diag_path),
                    note="Old crash reports; safe to clear",
                    dataless_skipped=diag_dl,
                )
            )

    logs_root = HOME / "Library" / "Logs"
    if logs_root.exists() and not is_whitelisted(str(logs_root), whitelist):
        idx = 0
        try:
            for entry in logs_root.iterdir():
                if entry.name == "DiagnosticReports" or is_whitelisted(str(entry), whitelist):
                    continue
                size_b, dl = calc_path_size(entry, perm_errors)
                if size_b < min_bytes:
                    continue
                idx += 1
                items.append(
                    ScanItem(
                        id=f"log_{idx:02d}",
                        category="logs",
                        tier="L1",
                        title=f"App Logs: {entry.name}",
                        size_bytes=size_b,
                        action_type="path_contents" if entry.is_dir() else "path_item",
                        target_path=str(entry),
                        note="Application text logs; safe to clear",
                        dataless_skipped=dl,
                    )
                )
        except PermissionError:
            perm_errors.append(str(logs_root))

    # Sandboxed Container Logs (~/Library/Containers/*/Data/Library/Logs)
    containers_root = HOME / "Library" / "Containers"
    if containers_root.exists():
        c_log_idx = 0
        try:
            for cdir in containers_root.iterdir():
                if not cdir.is_dir() or cdir.name.startswith("com.apple."):
                    continue
                clog = cdir / "Data" / "Library" / "Logs"
                if not clog.exists() or not clog.is_dir() or is_whitelisted(str(clog), whitelist):
                    continue
                sb, dl = calc_path_size(clog, perm_errors, max_depth=8)
                if sb >= min_bytes:
                    c_log_idx += 1
                    items.append(
                        ScanItem(
                            id=f"log_container_{c_log_idx:02d}",
                            category="logs",
                            tier="L1",
                            title=f"沙盒应用日志 · {cdir.name}",
                            size_bytes=sb,
                            action_type="path_contents",
                            target_path=str(clog),
                            note="沙盒容器运行诊断日志，可安全清理",
                            dataless_skipped=dl,
                        )
                    )
        except PermissionError:
            perm_errors.append(str(containers_root))
    return items


def scan_browsers_and_electron(
    min_bytes: int,
    running_procs: Sequence[str],
    whitelist: Sequence[str],
    perm_errors: List[str],
) -> List[ScanItem]:
    items: List[ScanItem] = []
    browser_specs = [
        ("browser_chrome", "Google Chrome Cache", HOME / "Library" / "Caches" / "Google" / "Chrome", ["google chrome", "chrome"]),
        ("browser_edge", "Microsoft Edge Cache", HOME / "Library" / "Caches" / "Microsoft Edge", ["microsoft edge", "msedge"]),
        ("browser_arc", "Arc Browser Cache", HOME / "Library" / "Caches" / "company.thebrowser.Browser", ["arc"]),
        ("browser_brave", "Brave Browser Cache", HOME / "Library" / "Caches" / "BraveSoftware" / "Brave-Browser", ["brave"]),
        ("browser_firefox", "Firefox Cache", HOME / "Library" / "Caches" / "Firefox", ["firefox"]),
    ]
    for item_id, title, path, proc_keys in browser_specs:
        if not path.exists() or is_whitelisted(str(path), whitelist):
            continue
        size_b, dl = calc_path_size(path, perm_errors)
        if size_b < min_bytes:
            continue
        running_matches = match_running_app(proc_keys, running_procs)
        is_running = bool(running_matches)
        items.append(
            ScanItem(
                id=item_id,
                category="browsers",
                tier="L2",
                title=title,
                size_bytes=size_b,
                action_type="path_contents",
                target_path=str(path),
                running=is_running,
                running_matches=running_matches,
                note="Web cache only (preserves Cookies/Bookmarks/Sessions); quit browser first" if is_running else "Web cache only (preserves Cookies/Bookmarks/Sessions)",
                dataless_skipped=dl,
            )
        )

    # Deep Chromium / Electron / Updater / WebKit scanner (1-level & 2-level vendor dirs + Profiles/Partitions + Containers)
    app_support = HOME / "Library" / "Application Support"
    skip_app_roots = {"Apple", "MobileSync", "com.apple.idleassetsd", "CloudDocs", "AddressBook", "Knowledge", "orca"}
    candidate_app_roots: List[Tuple[str, Path]] = []

    if app_support.exists():
        try:
            for d1 in app_support.iterdir():
                if not d1.is_dir() or d1.is_symlink() or d1.name in skip_app_roots or d1.name.startswith("com.apple."):
                    continue
                candidate_app_roots.append((d1.name, d1))
                # Check 2-level vendor folders (e.g. Citro Labs/ego lite, Google/Chrome, Microsoft/Edge, BraveSoftware/Brave-Browser)
                if d1.name in ("Citro Labs", "Google", "Microsoft", "BraveSoftware", "Mozilla", "Vivaldi", "Arc"):
                    try:
                        for d2 in d1.iterdir():
                            if d2.is_dir() and not d2.is_symlink():
                                candidate_app_roots.append((f"{d1.name}/{d2.name}", d2))
                    except OSError:
                        pass
        except PermissionError:
            perm_errors.append(str(app_support))

    containers_root = HOME / "Library" / "Containers"
    if containers_root.exists():
        try:
            for cdir in containers_root.iterdir():
                if not cdir.is_dir() or cdir.name.startswith("com.apple.") or cdir.name in ("com.tencent.WeWorkMac", "com.tencent.xinWeChat"):
                    continue
                c_as = cdir / "Data" / "Library" / "Application Support"
                if c_as.exists() and c_as.is_dir():
                    try:
                        for sub_app in c_as.iterdir():
                            if sub_app.is_dir() and not sub_app.is_symlink():
                                candidate_app_roots.append((f"{sub_app.name} ({cdir.name})", sub_app))
                    except OSError:
                        pass
        except PermissionError:
            pass

    seen_targets: Set[str] = set()
    e_idx = 0
    updater_dir_names = {"update", "updates", "hot_fix", "SquirrelTemp", "EgoUpdater", "Updater"}

    def emit_browser_cache(label: str, sub_label: str, target_p: Path, proc_hint: str) -> None:
        nonlocal e_idx
        real_p = os.path.realpath(str(target_p))
        if real_p in seen_targets or not target_p.exists() or not target_p.is_dir() or is_whitelisted(str(target_p), whitelist):
            return
        forb, _ = is_forbidden_path(str(target_p))
        if forb:
            return
        sb, dl = calc_path_size(target_p, perm_errors, max_depth=10)
        if sb < min_bytes:
            return
        seen_targets.add(real_p)
        rm = match_running_app([proc_hint.split("/")[0]], running_procs)
        e_idx += 1
        items.append(
            ScanItem(
                id=f"electron_{e_idx:03d}",
                category="browsers",
                tier="L1" if not rm else "L2",
                title=f"应用内核缓存 · {label}/{sub_label}",
                size_bytes=sb,
                action_type="path_contents",
                target_path=str(target_p),
                running=bool(rm),
                running_matches=rm,
                note="纯网页/着色器/更新包缓存（保留登录态 Cookies、Local Storage 与数据库）",
                dataless_skipped=dl,
            )
        )

    for label, root_p in candidate_app_roots:
        base_name = root_p.name
        if base_name in updater_dir_names or base_name.endswith("Updater"):
            emit_browser_cache(label, "自动更新安装包缓存", root_p, base_name)
            continue
        for sub_name in ELECTRON_SAFE_CACHE_SUBDIRS:
            emit_browser_cache(label, sub_name, root_p / sub_name, base_name)
        for upd_name in updater_dir_names:
            emit_browser_cache(label, upd_name, root_p / upd_name, base_name)

        # Profile subfolders: Default, Profile 1..N, Guest Profile, Partitions/*
        profile_dirs: List[Tuple[str, Path]] = []
        try:
            for child in root_p.iterdir():
                if not child.is_dir() or child.is_symlink():
                    continue
                cname = child.name
                if cname == "Default" or cname == "Guest Profile" or cname.startswith("Profile "):
                    profile_dirs.append((cname, child))
                elif cname == "Partitions":
                    for part in child.iterdir():
                        if part.is_dir() and not part.is_symlink():
                            profile_dirs.append((f"Partitions/{part.name}", part))
        except OSError:
            pass

        for prof_label, prof_p in profile_dirs:
            for sub_name in ELECTRON_SAFE_CACHE_SUBDIRS:
                emit_browser_cache(label, f"{prof_label}/{sub_name}", prof_p / sub_name, base_name)

    # WebKit WebsiteData Origin CacheStorage (preserves Cookies/LocalStorage/IndexedDB)
    webkit_roots: List[Tuple[str, Path]] = [("WebKit", HOME / "Library" / "WebKit")]
    if containers_root.exists():
        try:
            for cdir in containers_root.iterdir():
                if not cdir.is_dir() or cdir.name.startswith("com.apple."):
                    continue
                wk = cdir / "Data" / "Library" / "WebKit"
                if wk.exists():
                    webkit_roots.append((cdir.name, wk))
        except OSError:
            pass

    wk_idx = 0
    for wk_label, wk_root in webkit_roots:
        ws_default = wk_root / "WebsiteData" / "Default"
        if not ws_default.exists():
            continue
        try:
            for h1 in ws_default.iterdir():
                if not h1.is_dir():
                    continue
                cs_dir = h1 / h1.name / "CacheStorage"
                if cs_dir.exists() and cs_dir.is_dir() and not is_whitelisted(str(cs_dir), whitelist):
                    sb, dl = calc_path_size(cs_dir, perm_errors, max_depth=8)
                    if sb >= max(min_bytes, 15 * 1024 * 1024):
                        wk_idx += 1
                        items.append(
                            ScanItem(
                                id=f"webkit_cs_{wk_idx:03d}",
                                category="browsers",
                                tier="L1",
                                title=f"WebKit 离线网页缓存 · {wk_label} ({h1.name[:8]})",
                                size_bytes=sb,
                                action_type="path_contents",
                                target_path=str(cs_dir),
                                note="纯 WebKit CacheStorage 静态资源缓存（保留登录态与 LocalStorage）",
                                dataless_skipped=dl,
                            )
                        )
        except OSError:
            pass

    return items


def scan_im_apps(
    min_bytes: int,
    running_procs: Sequence[str],
    whitelist: Sequence[str],
    perm_errors: List[str],
    include_containers: bool = True,
) -> List[ScanItem]:
    items: List[ScanItem] = []
    idx = 0

    # WeChat 3.x & 4.0 safe cache/log/webview paths ONLY (never db_storage, c_history, login, or msg/file)
    wechat_candidates: List[Tuple[str, Path, str]] = [
        ("微信系统缓存 (Library/Caches)", HOME / "Library" / "Caches" / "com.tencent.xinWeChat", "微信通用缓存（不影响聊天记录与登录态）"),
    ]
    wc_container = HOME / "Library" / "Containers" / "com.tencent.xinWeChat" / "Data"
    if include_containers and wc_container.exists():
        xwechat_root = wc_container / "Documents" / "xwechat_files"
        if xwechat_root.exists():
            try:
                for acct_dir in xwechat_root.iterdir():
                    if acct_dir.is_dir():
                        for safe_sub in ("cache", "temp"):
                            p = acct_dir / safe_sub
                            if p.exists() and p.is_dir():
                                wechat_candidates.append((f"微信临时缓存 · {safe_sub} ({acct_dir.name[:8]})", p, "微信临时缓存目录（不触碰聊天数据库）"))
            except PermissionError:
                perm_errors.append(str(xwechat_root))

        app_data = wc_container / "Documents" / "app_data"
        if app_data.exists():
            for sub_n, label_n in [("log", "微信运行诊断日志"), ("crashinfo", "微信崩溃报告缓存")]:
                p = app_data / sub_n
                if p.exists() and p.is_dir():
                    wechat_candidates.append((label_n, p, "纯诊断日志与崩溃转储文件，可随时安全清理"))
            xf_cache = app_data / "radium" / "xfile" / "cache"
            if xf_cache.exists() and xf_cache.is_dir():
                wechat_candidates.append(("微信文件预览渲染缓存", xf_cache, "文件预览临时缓存（不影响原文件）"))
            rad_profiles = app_data / "radium" / "web" / "profiles"
            if rad_profiles.exists():
                try:
                    for wp in rad_profiles.iterdir():
                        if not wp.is_dir():
                            continue
                        tag = wp.name.split("_")[0]
                        for csub in ("Cache", "Code Cache", "GPUCache", "Service Worker/CacheStorage"):
                            cp = wp / csub
                            if cp.exists() and cp.is_dir():
                                wechat_candidates.append((f"微信内置网页与小程序缓存 ({tag}/{csub})", cp, "纯网页静态资源缓存（保留聊天记录、小程序登录态与本地存储）"))
                except OSError:
                    pass

    wechat_running = match_running_app(["wechat"], running_procs)
    for title, path, note_txt in wechat_candidates:
        if not path.exists() or is_whitelisted(str(path), whitelist):
            continue
        size_b, dl = calc_path_size(path, perm_errors, max_depth=8)
        if size_b < min_bytes:
            continue
        idx += 1
        items.append(
            ScanItem(
                id=f"im_wechat_{idx:02d}",
                category="im",
                tier="L1",
                title=title,
                size_bytes=size_b,
                action_type="path_contents",
                target_path=str(path),
                running=bool(wechat_running),
                running_matches=wechat_running,
                note=note_txt,
                dataless_skipped=dl,
            )
        )

    # Feishu / Lark caches
    caches_root = HOME / "Library" / "Caches"
    if caches_root.exists():
        lark_running = match_running_app(["feishu", "lark"], running_procs)
        l_idx = 0
        try:
            for entry in caches_root.iterdir():
                if "lark" not in entry.name.lower() and "feishu" not in entry.name.lower():
                    continue
                if is_whitelisted(str(entry), whitelist):
                    continue
                size_b, dl = calc_path_size(entry, perm_errors)
                if size_b < min_bytes:
                    continue
                l_idx += 1
                items.append(
                    ScanItem(
                        id=f"im_lark_{l_idx:02d}",
                        category="im",
                        tier="L2",
                        title=f"Feishu/Lark Cache: {entry.name}",
                        size_bytes=size_b,
                        action_type="path_contents" if entry.is_dir() else "path_item",
                        target_path=str(entry),
                        running=bool(lark_running),
                        running_matches=lark_running,
                        note="Feishu/Lark cache; quit app first" if lark_running else "Feishu/Lark regenerable cache",
                        dataless_skipped=dl,
                    )
                )
        except PermissionError:
            perm_errors.append(str(caches_root))

    if not include_containers:
        return items

    # WeWorkMac (企业微信): safe logs/temp/CEF/thumbnails (auto-eligible) + deep media caches (manual review only)
    wework_running = [
        os.path.basename(p) for p in running_procs
        if any(tok in os.path.basename(p).lower() for tok in ("wework", "wxwork", "企业微信"))
    ][:3]
    wework_is_running = bool(wework_running)
    ww_data = HOME / "Library" / "Containers" / "com.tencent.WeWorkMac" / "Data"

    ww_idx = 0
    cef_safe_subs = ("Cache", "Code Cache", "Service Worker/CacheStorage", "Service Worker/ScriptCache", "GPUCache", "DawnCache")
    for cef_root in [
        ww_data / "Documents" / "cefcache",
        ww_data / "Library" / "Application Support" / "WXWork" / "Data" / "cefcache",
    ]:
        if not cef_root.exists():
            continue
        try:
            for prof in cef_root.iterdir():
                if not prof.is_dir():
                    continue
                if prof.name == "component_crx_cache":
                    if not is_whitelisted(str(prof), whitelist):
                        sb, dl = calc_path_size(prof, perm_errors)
                        if sb >= min_bytes:
                            ww_idx += 1
                            items.append(
                                ScanItem(
                                    id=f"im_wework_cef_{ww_idx:02d}",
                                    category="im",
                                    tier="L1",
                                    title="企业微信内置浏览器组件缓存",
                                    size_bytes=sb,
                                    action_type="path_contents",
                                    target_path=str(prof),
                                    running=wework_is_running,
                                    running_matches=wework_running,
                                    strict_running_guard=True,
                                    note="企业微信内置网页组件缓存（保留在线文档登录态）",
                                    dataless_skipped=dl,
                                )
                            )
                    continue
                for sub_name in cef_safe_subs:
                    sub = prof / sub_name
                    if not sub.exists() or not sub.is_dir() or is_whitelisted(str(sub), whitelist):
                        continue
                    sb, dl = calc_path_size(sub, perm_errors, max_depth=8)
                    if sb < min_bytes:
                        continue
                    ww_idx += 1
                    items.append(
                        ScanItem(
                            id=f"im_wework_cef_{ww_idx:02d}",
                            category="im",
                            tier="L1",
                            title=f"企业微信网页引擎缓存 ({sub_name})",
                            size_bytes=sb,
                            action_type="path_contents",
                            target_path=str(sub),
                            running=wework_is_running,
                            running_matches=wework_running,
                            strict_running_guard=True,
                            note="纯网页静态资源缓存（保留 Cookies、IndexedDB 与文档登录态）",
                            dataless_skipped=dl,
                        )
                    )
        except PermissionError:
            perm_errors.append(str(cef_root))

    for item_id, title, wpath, wnote in [
        ("im_wework_log", "企业微信运行诊断日志 (WXWork/Log)", ww_data / "Library" / "Application Support" / "WXWork" / "Log", "历史滚动运行日志，可随时安全清理"),
        ("im_wework_wxtemp", "企业微信临时中转目录 (WXWork/Temp)", ww_data / "Library" / "Application Support" / "WXWork" / "Temp", "临时解包与截图缓存，不影响聊天附件"),
        ("im_wework_tmp", "企业微信沙盒临时文件 (Data/tmp)", ww_data / "tmp", "沙盒临时文件，可安全清理"),
    ]:
        if wpath.exists() and not is_whitelisted(str(wpath), whitelist):
            sb, dl = calc_path_size(wpath, perm_errors, max_depth=8)
            if sb >= min_bytes:
                items.append(
                    ScanItem(
                        id=item_id,
                        category="im",
                        tier="L1",
                        title=title,
                        size_bytes=sb,
                        action_type="path_contents",
                        target_path=str(wpath),
                        running=wework_is_running,
                        running_matches=wework_running,
                        note=wnote,
                        dataless_skipped=dl,
                    )
                )

    ww_profiles = ww_data / "Documents" / "Profiles"
    if ww_profiles.exists():
        p_idx = 0
        safe_profile_caches = [
            ("Emotions", "企业微信表情包与动态贴图缓存", "纯表情贴图缓存，查看时自动从云端重新加载，不丢聊天记录"),
            ("Emotion_Thumbnail", "企业微信表情缩略图缓存", "缩略图缓存，可无损自动重建"),
            ("Video_Thumbnail", "企业微信视频封面缩略图缓存", "视频封面缩略图缓存，可无损自动重建"),
            ("Link_Thumbnail", "企业微信链接卡片缩略图缓存", "网页链接预览缩略图，可无损自动重建"),
        ]
        deep_profile_caches = [
            ("Images", "企业微信历史聊天图片本地缓存", "需确认：聊天文字保留，仅释放已下载原图（较早且云端已过期的老图片清理后无法重下）"),
            ("Videos", "企业微信历史聊天视频本地缓存", "需确认：聊天文字保留，仅释放已播放视频本地副本"),
            ("Files", "企业微信历史接收办公文件缓存", "需确认：请确认重要办公文档已另存至文稿/桌面后再勾选清理"),
        ]
        try:
            for prof_d in ww_profiles.iterdir():
                caches_d = prof_d / "Caches"
                if not caches_d.is_dir():
                    continue
                ptag = prof_d.name[:6]
                for sub_n, title_n, note_n in safe_profile_caches:
                    sp = caches_d / sub_n
                    if sp.is_dir() and not is_whitelisted(str(sp), whitelist):
                        sb, dl = calc_path_size(sp, perm_errors, max_depth=6)
                        if sb >= min_bytes:
                            p_idx += 1
                            items.append(
                                ScanItem(
                                    id=f"im_wework_safe_{p_idx:02d}",
                                    category="im",
                                    tier="L1",
                                    title=f"{title_n} ({ptag})",
                                    size_bytes=sb,
                                    action_type="path_contents",
                                    target_path=str(sp),
                                    note=note_n,
                                    dataless_skipped=dl,
                                )
                            )
                for sub_n, title_n, note_n in deep_profile_caches:
                    dp = caches_d / sub_n
                    if dp.is_dir() and not is_whitelisted(str(dp), whitelist):
                        sb, dl = calc_path_size(dp, perm_errors, max_depth=6)
                        if sb >= min_bytes:
                            p_idx += 1
                            items.append(
                                ScanItem(
                                    id=f"im_wework_deep_{p_idx:02d}",
                                    category="im",
                                    tier="L2",
                                    title=f"{title_n} ({ptag})",
                                    size_bytes=sb,
                                    action_type="path_contents",
                                    target_path=str(dp),
                                    note=note_n,
                                    dataless_skipped=dl,
                                    quick_eligible=False,
                                )
                            )
        except OSError:
            pass

    return items


def scan_dev_tools(
    min_bytes: int,
    running_procs: Sequence[str],
    whitelist: Sequence[str],
    perm_errors: List[str],
) -> List[ScanItem]:
    items: List[ScanItem] = []

    # 1. Xcode DerivedData (L1), Archives & DeviceSupport (L3 Advisory)
    xcode_specs = [
        ("dev_xcode_derived", "L1", "Xcode DerivedData", HOME / "Library" / "Developer" / "Xcode" / "DerivedData", "path_contents", "Safe to clear; rebuilds on next Xcode compile"),
        ("dev_xcode_archives", "L3", "Xcode Archives (Advisory)", HOME / "Library" / "Developer" / "Xcode" / "Archives", "advisory", "Contains release builds & dSYMs; inspect manually in Xcode Organizer"),
        ("dev_xcode_devicesupport", "L3", "Xcode iOS DeviceSupport (Advisory)", HOME / "Library" / "Developer" / "Xcode" / "iOS DeviceSupport", "advisory", "Old iOS debug symbols; remove unused iOS versions manually"),
    ]
    xcode_running = match_running_app(["xcode"], running_procs)
    for item_id, tier, title, path, action_type, note in xcode_specs:
        if not path.exists() or is_whitelisted(str(path), whitelist):
            continue
        size_b, dl = calc_path_size(path, perm_errors)
        if size_b < min_bytes:
            continue
        items.append(
            ScanItem(
                id=item_id,
                category="dev",
                tier="L2" if (tier == "L1" and xcode_running) else tier,
                title=title,
                size_bytes=size_b,
                action_type=action_type,
                target_path=str(path),
                running=bool(xcode_running) if tier == "L1" else False,
                running_matches=xcode_running if tier == "L1" else [],
                note=note,
                dataless_skipped=dl,
            )
        )

    # Unavailable Xcode Simulators (check only if xcrun exists)
    if shutil.which("xcrun"):
        rc, out, _ = run_cmd_capture(["xcrun", "simctl", "list", "devices", "unavailable", "-j"], timeout=8)
        if rc == 0 and out:
            try:
                data = json.loads(out)
                unavail_count = sum(len(devs) for devs in data.get("devices", {}).values())
                if unavail_count > 0:
                    items.append(
                        ScanItem(
                            id="dev_xcode_simulators",
                            category="dev",
                            tier="L1",
                            title=f"Unavailable CoreSimulators ({unavail_count} devices)",
                            size_bytes=0,
                            action_type="native_cmd",
                            command=["xcrun", "simctl", "delete", "unavailable"],
                            note="Runs native `xcrun simctl delete unavailable`",
                        )
                    )
            except Exception:
                pass

    # 1b. macOS DARWIN_USER_CACHE_DIR (/var/folders/.../C) Clang/Swift ModuleCache & Python bytecode
    rc_dc, darwin_cache_str, _ = run_cmd_capture(["/usr/bin/getconf", "DARWIN_USER_CACHE_DIR"], timeout=4)
    if rc_dc == 0 and darwin_cache_str.strip():
        dc_root = Path(darwin_cache_str.strip())
        apple_compiler_running = match_running_app(["xcode", "swiftc", "swift-frontend", "clang"], running_procs)
        clang_dirs = [dc_root / "clang" / "ModuleCache", dc_root / "clang" / "ModuleCache.noindex"]
        for extra_clang in dc_root.glob("org.llvm.clang*"):
            clang_dirs.append(extra_clang)
        for idx_c, cdir in enumerate(clang_dirs):
            if not cdir.exists() or is_whitelisted(str(cdir), whitelist):
                continue
            sb, dl = calc_path_size(cdir, perm_errors)
            if sb >= min_bytes:
                items.append(
                    ScanItem(
                        id="dev_darwin_clang_cache" if idx_c == 0 else f"dev_darwin_clang_cache_{idx_c}",
                        category="dev",
                        tier="L2" if apple_compiler_running else "L1",
                        title="Apple Swift / Clang 编译模块缓存",
                        size_bytes=sb,
                        action_type="path_contents",
                        target_path=str(cdir),
                        running=bool(apple_compiler_running),
                        running_matches=apple_compiler_running,
                        strict_running_guard=True,
                        note="System compiler module cache in DARWIN_USER_CACHE_DIR; safely regenerated on next build",
                        dataless_skipped=dl,
                    )
                )
        py_dc = dc_root / "com.apple.python3"
        if py_dc.exists() and not is_whitelisted(str(py_dc), whitelist):
            sb, dl = calc_path_size(py_dc, perm_errors)
            if sb >= min_bytes:
                items.append(
                    ScanItem(
                        id="dev_darwin_py_cache",
                        category="dev",
                        tier="L1",
                        title="macOS Python 字节码缓存",
                        size_bytes=sb,
                        action_type="path_contents",
                        target_path=str(py_dc),
                        note="Cached .pyc bytecode in DARWIN_USER_CACHE_DIR",
                        dataless_skipped=dl,
                    )
                )

    # 2. Homebrew Cache (native CLI)
    if shutil.which("brew"):
        rc, brew_cache, _ = run_cmd_capture(["brew", "--cache"], timeout=8)
        if rc == 0 and brew_cache and Path(brew_cache).exists() and not is_whitelisted(brew_cache, whitelist):
            size_b, dl = calc_path_size(Path(brew_cache), perm_errors)
            if size_b >= min_bytes:
                items.append(
                    ScanItem(
                        id="dev_brew",
                        category="dev",
                        tier="L1",
                        title="Homebrew Download Cache",
                        size_bytes=size_b,
                        action_type="native_cmd",
                        target_path=brew_cache,
                        command=["brew", "cleanup", "--prune=all"],
                        note="Runs native `brew cleanup --prune=all`",
                        dataless_skipped=dl,
                    )
                )

    # 3. Python uv & pip caches (native CLI preferred)
    for item_id, title, paths, cli_bin, cli_cmd in [
        ("dev_uv", "Python uv Cache", [HOME / ".cache" / "uv", HOME / "Library" / "Caches" / "uv"], "uv", ["uv", "cache", "clean"]),
        ("dev_pip", "Python pip Cache", [HOME / "Library" / "Caches" / "pip", HOME / ".cache" / "pip"], "pip3", ["pip3", "cache", "purge"]),
        ("dev_npm", "Node npm Cache", [HOME / ".npm" / "_cacache"], "npm", ["npm", "cache", "clean", "--force"]),
        ("dev_go", "Go Build Cache", [HOME / "Library" / "Caches" / "go-build", HOME / ".cache" / "go-build"], "go", ["go", "clean", "-cache"]),
    ]:
        total = 0
        dl_total = 0
        existing_path = None
        for p in paths:
            if p.exists() and not is_whitelisted(str(p), whitelist):
                sb, dl = calc_path_size(p, perm_errors)
                total += sb
                dl_total += dl
                if existing_path is None:
                    existing_path = str(p)
        if total >= min_bytes:
            has_cli = bool(shutil.which(cli_bin))
            items.append(
                ScanItem(
                    id=item_id,
                    category="dev",
                    tier="L1",
                    title=title,
                    size_bytes=total,
                    action_type="native_cmd" if has_cli else "path_contents",
                    target_path=existing_path,
                    command=cli_cmd if has_cli else None,
                    note=f"Runs native `{' '.join(cli_cmd)}`" if has_cli else "Regenerable package manager cache",
                    dataless_skipped=dl_total,
                )
            )

    # 4. pnpm store (NEVER rm -rf; native `pnpm store prune` only!)
    if shutil.which("pnpm"):
        rc, store_path, _ = run_cmd_capture(["pnpm", "store", "path"], timeout=8)
        if rc == 0 and store_path and Path(store_path).exists() and not is_whitelisted(store_path, whitelist):
            has_entries = any(Path(store_path).iterdir())
            if has_entries:
                items.append(
                    ScanItem(
                        id="dev_pnpm",
                        category="dev",
                        tier="L1",
                        title="pnpm 全局虚拟存储无引用包裁剪",
                        size_bytes=0,
                        action_type="native_cmd",
                        target_path=store_path,
                        command=["pnpm", "store", "prune"],
                        note="Total store size shown; `pnpm store prune` safely removes only unreferenced packages (preserves hardlinks)",
                        dataless_skipped=0,
                    )
                )

    # 5. Cargo / Gradle / Yarn / Bun caches (path-safe or advisory)
    extra_dev_paths = [
        ("dev_cargo_cache", "L1", "Cargo Registry 下载包缓存 (~/.cargo/registry/cache)", HOME / ".cargo" / "registry" / "cache", "path_contents", "Rust crate 下载归档缓存，可安全清理"),
        ("dev_gradle_caches", "L1", "Gradle 构建与依赖包缓存 (~/.gradle/caches)", HOME / ".gradle" / "caches", "path_contents", "Gradle 本地依赖包缓存，下次构建时按需下载"),
        ("dev_bun_cache", "L1", "Bun 包下载缓存 (~/.bun/install/cache)", HOME / ".bun" / "install" / "cache", "path_contents", "Bun 全局安装包缓存"),
        ("dev_npm_cacache", "L1", "npm 包下载缓存 (~/.npm/_cacache)", HOME / ".npm" / "_cacache", "path_contents", "npm HTTP 下载归档缓存，不影响 node_modules"),
        ("dev_node_cache", "L1", "Node.js 运行时编译缓存 (~/.cache/node)", HOME / ".cache" / "node", "path_contents", "Node.js 下载与编译缓存"),
        ("dev_hermes_pnpm", "L1", "Hermes 隔离 pnpm 下载包缓存 (~/.hermes/cache/pnpm)", HOME / ".hermes" / "cache" / "pnpm", "path_contents", "Hermes 隔离包归档缓存，不影响已安装技能与虚拟环境"),
        ("dev_hermes_uv", "L1", "Hermes 隔离 uv Python 包缓存 (~/.hermes/cache/uv)", HOME / ".hermes" / "cache" / "uv", "path_contents", "Hermes Python wheel 下载缓存，不影响运行环境"),
        ("dev_codex_cli_cache", "L1", "Codex CLI 更新包缓存 (~/.cache/codex-official-cli)", HOME / ".cache" / "codex-official-cli", "path_contents", "Codex CLI 历史下载包缓存"),
        ("dev_codex_tmp", "L1", "Codex 临时运行文件 (~/.codex/.tmp)", HOME / ".codex" / ".tmp", "path_contents", "临时运行文件（保留会话记录与数据库）"),
        ("dev_codex_cache", "L1", "Codex 运行缓存 (~/.codex/cache)", HOME / ".codex" / "cache", "path_contents", "可重建缓存（保留会话记录与数据库）"),
        ("dev_grok_updater", "L1", "Grok Bot 历史更新残留包 (sand-update-kept)", HOME / "Library" / "Application Support" / "Grok Bot" / "sand-update-kept", "path_contents", "已安装完成的历史更新压缩包"),
        ("dev_agycli_log", "L1", "Antigravity CLI 运行日志 (~/.gemini/antigravity-cli/log)", HOME / ".gemini" / "antigravity-cli" / "log", "path_contents", "CLI 诊断日志，不影响对话记录"),
    ]
    if Path("/Applications/Hermes.app").exists() and not any("electron-packager" in p or "electron-builder" in p for p in running_procs):
        extra_dev_paths.extend([
            ("dev_hermes_desk_build", "L1", "Hermes Desktop 打包临时中间目录 (apps/desktop/build)", HOME / ".hermes" / "hermes-agent" / "apps" / "desktop" / "build", "path_item", "Electron 打包中间产物，已安装至 /Applications 后可安全释放"),
            ("dev_hermes_desk_rel", "L1", "Hermes Desktop 打包输出副本 (apps/desktop/release)", HOME / ".hermes" / "hermes-agent" / "apps" / "desktop" / "release", "path_item", "Electron 本地安装包输出副本，不影响运行中的 Hermes"),
        ])
    for item_id, tier, title, path, action_type, note in extra_dev_paths:
        if not path.exists() or is_whitelisted(str(path), whitelist):
            continue
        size_b, dl = calc_path_size(path, perm_errors)
        if size_b < min_bytes:
            continue
        items.append(
            ScanItem(
                id=item_id,
                category="dev",
                tier=tier,
                title=title,
                size_bytes=size_b,
                action_type=action_type,
                target_path=str(path),
                note=note,
                dataless_skipped=dl,
            )
        )

    # 5b. Codex orphaned marketplace plugin git-clone staging dirs (>15 min old)
    codex_staging = HOME / ".codex" / "plugins" / ".marketplace-plugin-source-staging"
    if codex_staging.is_dir() and not is_whitelisted(str(codex_staging), whitelist):
        now_ts = time.time()
        for idx_s, st_dir in enumerate(sorted(codex_staging.iterdir())):
            if not st_dir.is_dir() or not st_dir.name.startswith("marketplace-plugin-source-"):
                continue
            try:
                if now_ts - st_dir.stat().st_mtime < 900:
                    continue
            except OSError:
                continue
            sz_s, dl_s = calc_path_size(st_dir, perm_errors)
            if sz_s >= min_bytes:
                items.append(
                    ScanItem(
                        id=f"dev_codex_staging_{idx_s:02d}",
                        category="dev",
                        tier="L1",
                        title=f"Codex 插件市场失败克隆临时残骸 ({st_dir.name})",
                        size_bytes=sz_s,
                        action_type="path_item",
                        target_path=str(st_dir),
                        note="超过 15 分钟未完成的插件克隆临时目录，可安全清理",
                        dataless_skipped=dl_s,
                    )
                )

    # 6. Playwright smart orphan-revision detector (always safe even when ms-playwright is whitelisted!)
    pw_lib = HOME / "Library" / "Caches" / "ms-playwright"
    pw_links = pw_lib / ".links"
    if pw_lib.exists() and pw_links.exists():
        referenced_dirs: Set[str] = set()
        try:
            for link_file in pw_links.iterdir():
                if not link_file.is_file():
                    continue
                target_str = link_file.read_text(encoding="utf-8", errors="ignore").strip()
                bj_path = Path(target_str) / "browsers.json"
                if not bj_path.exists():
                    continue
                try:
                    bj = json.loads(bj_path.read_text(encoding="utf-8"))
                    for b in bj.get("browsers", []):
                        bname = str(b.get("name", "")).replace("-", "_")
                        brev = str(b.get("revision", ""))
                        if bname and brev:
                            referenced_dirs.add(f"{bname}-{brev}")
                            referenced_dirs.add(f"{b.get('name', '')}-{brev}")
                except Exception:
                    pass
        except OSError:
            pass

        if referenced_dirs:
            pw_orph_idx = 0
            known_prefixes = ("chromium-", "chromium_headless_shell-", "webkit-", "firefox-")
            try:
                for entry in pw_lib.iterdir():
                    if not entry.is_dir() or not entry.name.startswith(known_prefixes):
                        continue
                    if entry.name in referenced_dirs:
                        continue
                    size_b, dl = calc_path_size(entry, perm_errors)
                    if size_b < min_bytes:
                        continue
                    pw_orph_idx += 1
                    items.append(
                        ScanItem(
                            id=f"dev_pw_orphan_{pw_orph_idx:02d}",
                            category="dev",
                            tier="L1",
                            title=f"Unreferenced Playwright Browser: {entry.name}",
                            size_bytes=size_b,
                            action_type="path_item",
                            target_path=str(entry),
                            note="Not referenced by any active project in ms-playwright/.links; safe to delete",
                            dataless_skipped=dl,
                        )
                    )
            except OSError:
                pass

    # 6b. Playwright / Puppeteer full caches (L2, excluded from quick-clean to protect automation!)
    pw_specs = [
        ("dev_playwright_lib", "Playwright Browsers (~/Library/Caches/ms-playwright)", HOME / "Library" / "Caches" / "ms-playwright"),
        ("dev_playwright_dot", "Playwright Browsers (~/.cache/ms-playwright)", HOME / ".cache" / "ms-playwright"),
        ("dev_puppeteer", "Puppeteer Browsers (~/.cache/puppeteer)", HOME / ".cache" / "puppeteer"),
    ]
    for item_id, title, path in pw_specs:
        if not path.exists() or is_whitelisted(str(path), whitelist):
            continue
        size_b, dl = calc_path_size(path, perm_errors)
        if size_b < min_bytes:
            continue
        items.append(
            ScanItem(
                id=item_id,
                category="dev",
                tier="L2",
                title=title,
                size_bytes=size_b,
                action_type="path_contents",
                target_path=str(path),
                note="WARNING: Browser binaries may be used by local automation/skills; re-download required if deleted",
                dataless_skipped=dl,
                quick_eligible=False,
            )
        )

    # 7. Stale project build artifacts (tw93/Mole pattern: >14d untouched node_modules/.next/target/.venv in ~/Documents, excluding Orca)
    docs_root = HOME / "Documents"
    if docs_root.exists():
        stale_cutoff = time.time() - 14 * 86400
        artifact_names = {"node_modules", ".next", "target", ".venv"}
        protected_proj_prefixes = (str(HOME / "orca"), str(docs_root / "orca-ui"))
        st_idx = 0
        stack_dirs: List[Tuple[Path, int]] = [(docs_root, 0)]
        while stack_dirs and st_idx < 20:
            cur_d, depth = stack_dirs.pop()
            if depth > 4:
                continue
            if any(str(cur_d).startswith(pref) for pref in protected_proj_prefixes):
                continue
            try:
                for sub in cur_d.iterdir():
                    if not sub.is_dir() or sub.is_symlink():
                        continue
                    if sub.name.startswith(".") and sub.name not in artifact_names:
                        continue
                    if sub.name in artifact_names:
                        if is_whitelisted(str(sub), whitelist):
                            continue
                        try:
                            mtime = sub.stat().st_mtime
                        except OSError:
                            continue
                        if mtime > stale_cutoff:
                            continue
                        sb, dl = calc_path_size(sub, perm_errors, max_depth=12)
                        if sb >= max(min_bytes, 50 * 1024 * 1024):
                            age_d = int((time.time() - mtime) // 86400)
                            st_idx += 1
                            rel_parent = sub.parent.name
                            items.append(
                                ScanItem(
                                    id=f"dev_stale_artifact_{st_idx:02d}",
                                    category="dev",
                                    tier="L2",
                                    title=f"闲置项目依赖/构建 ({age_d}天未动): {rel_parent}/{sub.name}",
                                    size_bytes=sb,
                                    action_type="path_item",
                                    target_path=str(sub),
                                    note="超过14天未修改的项目依赖/构建目录，可按需勾选清理（下次开发重新 install 即可）",
                                    dataless_skipped=dl,
                                    quick_eligible=False,
                                )
                            )
                    else:
                        stack_dirs.append((sub, depth + 1))
            except OSError:
                continue

    # 8. Docker / OrbStack diagnostics
    if shutil.which("docker"):
        rc, out, _ = run_cmd_capture(["docker", "system", "df", "--format", "{{json .}}"], timeout=8)
        if rc == 0 and out:
            reclaim_notes: List[str] = []
            for line in out.splitlines():
                try:
                    row = json.loads(line)
                    reclaim_notes.append(f"{row.get('Type')}: size={row.get('Size')}, reclaimable={row.get('Reclaimable')}")
                except Exception:
                    pass
            if reclaim_notes:
                items.append(
                    ScanItem(
                        id="dev_docker_build",
                        category="dev",
                        tier="L2",
                        title="Docker Build Cache Prune",
                        size_bytes=0,
                        action_type="native_cmd",
                        command=["docker", "builder", "prune", "-f"],
                        note=" | ".join(reclaim_notes),
                        quick_eligible=False,
                    )
                )

    orb_path = HOME / "Library" / "Group Containers" / "HUAQ24HBR6.dev.orbstack"
    if orb_path.exists():
        size_b, dl = calc_path_size(orb_path, perm_errors)
        if size_b >= min_bytes:
            items.append(
                ScanItem(
                    id="dev_orbstack_disk",
                    category="dev",
                    tier="L3",
                    title="OrbStack Disk Data (Advisory)",
                    size_bytes=size_b,
                    action_type="advisory",
                    target_path=str(orb_path),
                    note="Manage via `docker system prune` or OrbStack Settings -> Storage (never delete Group Container directly)",
                    dataless_skipped=dl,
                )
            )

    return items


def scan_ai_models(
    min_bytes: int,
    whitelist: Sequence[str],
    perm_errors: List[str],
) -> List[ScanItem]:
    items: List[ScanItem] = []
    specs = [
        ("ai_ollama", "Ollama 本地大模型权重 (~/.ollama/models)", HOME / ".ollama" / "models", "path_contents", "需确认：删除后再次运行对应本地模型需重新拉取"),
        ("ai_huggingface", "HuggingFace 模型权重缓存 (~/.cache/huggingface)", HOME / ".cache" / "huggingface", "path_contents", "需确认：本地推理/训练下载的权重缓存"),
        ("ai_lmstudio", "LM Studio 模型库 (~/.lmstudio/models)", HOME / ".lmstudio" / "models", "path_contents", "需确认：本地 GGUF 模型文件"),
        ("ai_modelscope", "ModelScope 模型缓存 (~/.cache/modelscope)", HOME / ".cache" / "modelscope", "path_contents", "需确认：魔搭社区下载的模型缓存"),
        ("ai_realesrgan", "Real-ESRGAN 超分模型缓存 (~/.cache/realesrgan)", HOME / ".cache" / "realesrgan", "path_contents", "需确认：视频/图像超分权重缓存，下次使用自动重下"),
        ("ai_codex_images", "Codex 历史生成图片缓存 (~/.codex/generated_images)", HOME / ".codex" / "generated_images", "path_contents", "需确认：历史 AI 生成图片副本"),
        ("ai_hermes_snaps", "Hermes 历史状态快照备份 (~/.hermes/state-snapshots)", HOME / ".hermes" / "state-snapshots", "path_contents", "需确认：历史状态自动快照备份（不影响当前运行库）"),
    ]
    for item_id, title, path, act_t, note in specs:
        if not path.exists() or is_whitelisted(str(path), whitelist):
            continue
        size_b, dl = calc_path_size(path, perm_errors, max_depth=10)
        if size_b < min_bytes:
            continue
        items.append(
            ScanItem(
                id=item_id,
                category="ai",
                tier="L2",
                title=title,
                size_bytes=size_b,
                action_type=act_t,
                target_path=str(path),
                note=note,
                dataless_skipped=dl,
                quick_eligible=False,
            )
        )

    hermes_dir = HOME / ".hermes"
    if hermes_dir.exists():
        b_idx = 0
        try:
            for bak in hermes_dir.glob("state.db.bak-*"):
                if not bak.is_file() or is_whitelisted(str(bak), whitelist):
                    continue
                try:
                    st = bak.lstat()
                except OSError:
                    continue
                sb = int(st.st_blocks) * 512
                if sb >= min_bytes:
                    b_idx += 1
                    items.append(
                        ScanItem(
                            id=f"ai_hermes_dbbak_{b_idx:02d}",
                            category="ai",
                            tier="L2",
                            title=f"Hermes 旧版数据库备份 ({bak.name})",
                            size_bytes=sb,
                            action_type="path_item",
                            target_path=str(bak),
                            note="需确认：旧版本升级遗留的 SQLite 备份文件（当前 state.db 不受影响）",
                            quick_eligible=False,
                        )
                    )
        except OSError:
            pass
    return items


def scan_system_and_media(
    min_bytes: int,
    whitelist: Sequence[str],
    perm_errors: List[str],
) -> List[ScanItem]:
    items: List[ScanItem] = []

    # Trash (~/.Trash)
    if TRASH_DIR.exists() and not is_whitelisted(str(TRASH_DIR), whitelist):
        size_b, dl = calc_path_size(TRASH_DIR, perm_errors)
        if size_b >= min_bytes:
            items.append(
                ScanItem(
                    id="sys_trash",
                    quick_eligible=False,
                    category="system",
                    tier="L2",
                    title="User Trash (~/.Trash)",
                    size_bytes=size_b,
                    action_type="path_contents",
                    target_path=str(TRASH_DIR),
                    note="Emptying Trash permanently deletes items already placed in Trash",
                    dataless_skipped=dl,
                )
            )

    # Aerial wallpapers / idleassetsd (L3 Advisory)
    for item_id, title, path in [
        ("sys_idleassets_sys", "macOS Aerial Wallpapers (/Library/.../idleassetsd)", Path("/Library/Application Support/com.apple.idleassetsd")),
        ("sys_idleassets_user", "macOS Aerial Wallpapers (~/Library/.../idleassetsd)", HOME / "Library" / "Application Support" / "com.apple.idleassetsd"),
        ("sys_ios_backups", "iOS / iPadOS Device Backups", HOME / "Library" / "Application Support" / "MobileSync" / "Backup"),
    ]:
        if not path.exists() or is_whitelisted(str(path), whitelist):
            continue
        size_b, dl = calc_path_size(path, perm_errors)
        if size_b < min_bytes:
            continue
        note = (
            "Switch Wallpaper from Aerial Shuffle to Static in System Settings before clearing"
            if "idleassets" in item_id
            else "Manage iOS backups via System Settings -> General -> Storage -> iOS Files"
        )
        items.append(
            ScanItem(
                id=item_id,
                category="system",
                tier="L3",
                title=title,
                size_bytes=size_b,
                action_type="advisory",
                target_path=str(path),
                note=note,
                dataless_skipped=dl,
            )
        )

    # DMG/PKG/ISO installers in ~/Downloads (manual selection only, excluded from unattended auto-guard)
    downloads = HOME / "Downloads"
    if downloads.exists():
        idx = 0
        try:
            for entry in downloads.iterdir():
                if not entry.is_file():
                    continue
                if entry.suffix.lower() not in (".dmg", ".pkg", ".iso"):
                    continue
                if is_whitelisted(str(entry), whitelist):
                    continue
                try:
                    st = os.lstat(entry)
                except OSError:
                    continue
                if is_dataless(st):
                    continue
                size_b = int(st.st_blocks) * 512
                if size_b < min_bytes:
                    continue
                age_days = max(0, int((time.time() - st.st_mtime) // 86400))
                age_str = f"{age_days}天前" if age_days > 0 else "近期"
                idx += 1
                items.append(
                    ScanItem(
                        id=f"sys_installer_{idx:02d}",
                        category="system",
                        tier="L2",
                        title=f"下载目录安装包 ({age_str}) · {entry.name}",
                        size_bytes=size_b,
                        action_type="path_item",
                        target_path=str(entry),
                        note="需确认：软件安装完成后即可安全删除对应的 .dmg / .pkg 镜像包",
                        quick_eligible=False,
                    )
                )
        except PermissionError:
            perm_errors.append(str(downloads))

    return items


def scan_snapshots() -> List[ScanItem]:
    snaps = list_apfs_snapshots()
    if not snaps:
        return []
    return [
        ScanItem(
            id="snap_local_apfs",
            category="snapshots",
            tier="L2",
            title=f"APFS Local Snapshots ({len(snaps)} found)",
            size_bytes=0,
            action_type="native_cmd",
            command=["tmutil", "thinlocalsnapshots", "/", "10000000000", "4"],
            note=f"Snapshots: {', '.join(snaps[:3])}{'...' if len(snaps) > 3 else ''}. May require sudo if permission denied.",
            quick_eligible=False,
        )
    ]


def scan_orphans(
    min_bytes: int,
    whitelist: Sequence[str],
    perm_errors: List[str],
) -> List[ScanItem]:
    """Deep orphan detector across Application Support, Containers, Group Containers & uninstalled IDE dot-dirs (L2 manual confirm)."""
    bundle_ids, app_names = get_installed_apps_metadata()
    if not bundle_ids and not app_names:
        return []

    ignored_vendors = {
        "apple", "com.apple", "google", "microsoft", "adobe", "jetbrains",
        "crashreporter", "cloudkit", "mobilesync", "knowledge", "caches",
        "syncservices", "dock", "finder", "safari", "mail", "spotlight",
        "fileprovider", "clouddocs", "addressbook", "callhistorydb",
        "icdd", "pip", "uv", "npm", "pnpm", "yarn", "homebrew", "gemini",
        "antigravity", "codex", "claude", "openai", "playwright", "ms-playwright",
        "orca", "hermes", "opencode", "qwen", "qoder", "gflow", "cua",
        "openmenubar", "dongtaizhuomian", "tenvideo", "wwmapp", "wework",
        "wecom", "xinwechat", "微信开发者工具", "wechatwebdevtools", "wps", "kingsoft", "nemux", "mumu", "citro",
        "ego", "clash", "quantumult", "shadowrocket", "windscribe", "telegram",
        "doubao", "manus", "alimail", "obsidian", "cocos", "t3code",
        "pyinstaller", "undetected_chromedriver", "memory-guard", "funning0423",
    }

    items: List[ScanItem] = []
    idx = 0
    min_orphan_bytes = max(min_bytes, 15 * 1024 * 1024)
    scan_roots = [
        ("Application Support", HOME / "Library" / "Application Support"),
        ("沙盒容器 Containers", HOME / "Library" / "Containers"),
        ("共享容器 Group Containers", HOME / "Library" / "Group Containers"),
        ("窗口状态 Saved State", HOME / "Library" / "Saved Application State"),
    ]
    for label, root in scan_roots:
        if not root.exists():
            continue
        is_group_container = (root.name == "Group Containers")
        try:
            for entry in root.iterdir():
                if not entry.is_dir() or entry.is_symlink() or is_whitelisted(str(entry), whitelist):
                    continue
                # Note: Group Containers root is in FORBIDDEN_SUBTREES for unattended safety, so skip Group Containers in cleanable list unless advisory
                if is_group_container:
                    continue
                low = entry.name.lower().removesuffix(".savedstate")
                if any(v in low for v in ignored_vendors):
                    continue
                matched = False
                if low in bundle_ids or low in app_names:
                    matched = True
                else:
                    for name in app_names:
                        if len(name) >= 4 and (name in low or low in name):
                            matched = True
                            break
                    if not matched:
                        for bid in bundle_ids:
                            if low == bid or low.startswith(bid + ".") or bid.startswith(low + "."):
                                matched = True
                                break
                if matched:
                    continue

                size_b, dl = calc_path_size(entry, perm_errors, max_depth=8)
                if size_b < min_orphan_bytes:
                    continue
                idx += 1
                items.append(
                    ScanItem(
                        id=f"orphan_{idx:02d}",
                        category="orphans",
                        tier="L2",
                        title=f"已卸载软件残留 ({label}) · {entry.name}",
                        size_bytes=size_b,
                        action_type="path_item",
                        target_path=str(entry),
                        note="需确认：未在 /Applications 检测到对应软件，若确认已卸载可勾选彻底清理",
                        dataless_skipped=dl,
                        quick_eligible=False,
                    )
                )
        except PermissionError:
            perm_errors.append(str(root))

    # Known heavy IDE/desktop dot-folders in ~ when corresponding .app is uninstalled
    dot_orphan_candidates = [
        (".trae-cn", ["trae"], "Trae 国内版 IDE 残留 (~/.trae-cn)"),
        (".trae", ["trae"], "Trae IDE 残留 (~/.trae)"),
        (".codebuddy", ["codebuddy"], "腾讯云 CodeBuddy 残留 (~/.codebuddy)"),
        (".kimi-work", ["kimi"], "Kimi 桌面工作台残留 (~/.kimi-work)"),
    ]
    for dot_name, app_tokens, dot_title in dot_orphan_candidates:
        dp = HOME / dot_name
        if not dp.exists() or not dp.is_dir() or is_whitelisted(str(dp), whitelist):
            continue
        if any(any(tok in n for tok in app_tokens) for n in app_names) or any(any(tok in b for tok in app_tokens) for b in bundle_ids):
            continue
        sb, dl = calc_path_size(dp, perm_errors, max_depth=8)
        if sb >= min_orphan_bytes:
            idx += 1
            items.append(
                ScanItem(
                    id=f"orphan_{idx:02d}",
                    category="orphans",
                    tier="L2",
                    title=dot_title,
                    size_bytes=sb,
                    action_type="path_item",
                    target_path=str(dp),
                    note="需确认：对应桌面客户端已不在应用程序目录，若不再使用可勾选清理",
                    dataless_skipped=dl,
                    quick_eligible=False,
                )
            )
    return items


def scan_large_files(
    min_mb: int,
    whitelist: Sequence[str],
    perm_errors: List[str],
    top_n: int = 15,
) -> List[ScanItem]:
    """Find top N largest non-dataless files in common user folders (strictly L3 Advisory)."""
    threshold = max(min_mb, 100) * 1024 * 1024
    roots = [HOME / "Downloads", HOME / "Desktop", HOME / "Documents", HOME / "Movies"]
    found: List[Tuple[int, str]] = []

    for root in roots:
        if not root.exists():
            continue
        stack: List[Tuple[str, int]] = [(str(root), 0)]
        while stack:
            curr, depth = stack.pop()
            if depth > 6:
                continue
            try:
                with os.scandir(curr) as it:
                    for entry in it:
                        if entry.name.startswith(".") or entry.name in ("node_modules", ".git", "Library"):
                            continue
                        try:
                            st = entry.stat(follow_symlinks=False)
                        except PermissionError:
                            perm_errors.append(entry.path)
                            continue
                        except OSError:
                            continue
                        if stat.S_ISLNK(st.st_mode) or is_dataless(st):
                            continue
                        if stat.S_ISDIR(st.st_mode):
                            # Skip macOS packages/bundles as atomic items
                            if entry.name.endswith((".app", ".photoslibrary", ".xcodeproj", ".xcworkspace")):
                                continue
                            stack.append((entry.path, depth + 1))
                        else:
                            phys = int(st.st_blocks) * 512
                            if phys >= threshold and not is_whitelisted(entry.path, whitelist):
                                found.append((phys, entry.path))
            except PermissionError:
                perm_errors.append(curr)
            except OSError:
                continue

    found.sort(key=lambda x: x[0], reverse=True)
    items: List[ScanItem] = []
    for idx, (size_b, path_str) in enumerate(found[:top_n], start=1):
        items.append(
            ScanItem(
                id=f"large_{idx:02d}",
                category="large",
                tier="L3",
                title=f"Large File: {os.path.basename(path_str)}",
                size_bytes=size_b,
                action_type="advisory",
                target_path=path_str,
                note="User file >=100MB; inspect and delete manually if no longer needed",
            )
        )
    return items


# ---------------------------------------------------------------------------
# Subcommand Implementations
# ---------------------------------------------------------------------------

def cmd_overview(args: argparse.Namespace) -> int:
    macos = get_macos_info()
    disk = get_disk_stats("/")
    snaps = list_apfs_snapshots()
    perm_errors: List[str] = []

    top_dirs_spec = [
        ("Home (~)", HOME),
        ("~/Library/Caches", HOME / "Library" / "Caches"),
        ("~/Library/Application Support", HOME / "Library" / "Application Support"),
        ("~/Library/Containers", HOME / "Library" / "Containers"),
        ("~/Library/Group Containers", HOME / "Library" / "Group Containers"),
        ("~/Library/Developer", HOME / "Library" / "Developer"),
        ("~/Downloads", HOME / "Downloads"),
        ("~/.Trash", TRASH_DIR),
    ]
    dir_breakdown: List[Dict[str, object]] = []
    for label, p in top_dirs_spec:
        if not p.exists():
            continue
        if p == HOME:
            # Skip full HOME walk in overview to keep it fast (<3s)
            continue
        size_b, dl = calc_path_size(p, perm_errors, max_depth=12)
        dir_breakdown.append(
            {
                "label": label,
                "path": str(p),
                "size_bytes": size_b,
                "size_human": format_bytes(size_b),
                "dataless_skipped": dl,
            }
        )
    dir_breakdown.sort(key=lambda d: int(d["size_bytes"]), reverse=True)

    payload = {
        "timestamp": dt.datetime.now().isoformat(timespec="seconds"),
        "macos": macos,
        "disk": disk,
        "apfs_local_snapshots": snaps,
        "key_directories": dir_breakdown,
        "permission_skipped_count": len(set(perm_errors)),
        "permission_skipped_sample": sorted(set(perm_errors))[:10],
    }

    if args.json:
        print(json.dumps(payload, indent=2, ensure_ascii=False))
        return 0

    print(f"# macOS Disk Overview ({macos['product_version']} build {macos['build_version']}, {macos['arch']})")
    print()
    print(f"- **Volume**: `{disk.get('volume_name', '/')}`")
    print(f"- **Total Capacity**: {format_bytes(int(disk['total_bytes']))}")
    print(f"- **Available Space**: **{format_bytes(int(disk['available_bytes']))}** (Used ~{disk['used_percent']}%)")
    if "apfs_container_free_bytes" in disk:
        print(f"- **APFS Container Free**: {format_bytes(int(disk['apfs_container_free_bytes']))}")
    print(f"- **APFS Local Snapshots**: {len(snaps)}" + (f" ({', '.join(snaps[:3])})" if snaps else " (none)"))
    print()
    print("## Key Directory Footprint (Physical APFS Blocks, Dataless Excluded)")
    print("| Directory | Physical Size | Dataless Skipped |")
    print("| :--- | ---: | ---: |")
    for row in dir_breakdown:
        print(f"| `{row['label']}` | {row['size_human']} | {row['dataless_skipped']} |")
    if perm_errors:
        uniq = sorted(set(perm_errors))
        print()
        print(f"> Note: {len(uniq)} paths skipped due to macOS TCC permissions (e.g., `{uniq[0]}`). Granting Full Disk Access to the terminal expands coverage if needed.")
    return 0


def cmd_scan(args: argparse.Namespace) -> int:
    all_cats = ["caches", "logs", "browsers", "im", "dev", "ai", "system", "snapshots", "orphans", "large"]
    if args.categories.strip().lower() == "all":
        selected = all_cats
    else:
        selected = [c.strip().lower() for c in args.categories.split(",") if c.strip()]
        unknown = [c for c in selected if c not in all_cats]
        if unknown:
            print(f"Error: unknown categories: {', '.join(unknown)}. Valid: {', '.join(all_cats)}", file=sys.stderr)
            return 2

    min_bytes = max(args.min_mb, 0) * 1024 * 1024
    is_dry = getattr(args, "dry_run", False)
    lock_fd = None if is_dry else try_acquire_lock_fd()
    if not is_dry and lock_fd is None:
        print("Error: another cleanup is currently running (cleaner.lock held).", file=sys.stderr)
        return 3
    try:
        return _run_cmd_scan_body(args, selected, min_bytes)
    finally:
        release_lock_fd(lock_fd)


def _run_cmd_scan_body(args: argparse.Namespace, selected: List[str], min_bytes: int) -> int:
    running_procs = get_running_processes()
    whitelist = load_whitelist()
    perm_errors: List[str] = []
    items: List[ScanItem] = []

    if "caches" in selected:
        items.extend(scan_user_caches(min_bytes, running_procs, whitelist, perm_errors))
    if "logs" in selected:
        items.extend(scan_logs(min_bytes, whitelist, perm_errors))
    if "browsers" in selected:
        items.extend(scan_browsers_and_electron(min_bytes, running_procs, whitelist, perm_errors))
    if "im" in selected:
        items.extend(scan_im_apps(min_bytes, running_procs, whitelist, perm_errors))
    if "dev" in selected:
        items.extend(scan_dev_tools(min_bytes, running_procs, whitelist, perm_errors))
    if "ai" in selected:
        items.extend(scan_ai_models(min_bytes, whitelist, perm_errors))
    if "system" in selected:
        items.extend(scan_system_and_media(min_bytes, whitelist, perm_errors))
    if "snapshots" in selected:
        items.extend(scan_snapshots())
    if "orphans" in selected:
        items.extend(scan_orphans(min_bytes, whitelist, perm_errors))
    if "large" in selected:
        items.extend(scan_large_files(args.min_mb, whitelist, perm_errors))

    # Localize scan item titles/notes when English CLI output is active
    if resolve_active_lang() == "en":
        _zh_en_prefixes = [
            ("企业微信网页引擎缓存", "WeCom Web Engine Cache"),
            ("企业微信内置浏览器组件缓存", "WeCom Built-in Browser Cache"),
            ("企业微信运行诊断日志", "WeCom Diagnostic Logs"),
            ("企业微信临时中转目录", "WeCom Temp Staging"),
            ("企业微信沙盒临时文件", "WeCom Sandbox Temp Files"),
            ("企业微信表情包与动态贴图缓存", "WeCom Stickers & Animated Cache"),
            ("企业微信表情缩略图缓存", "WeCom Sticker Thumbnails"),
            ("企业微信视频封面缩略图缓存", "WeCom Video Cover Thumbnails"),
            ("企业微信链接卡片缩略图缓存", "WeCom Link Card Thumbnails"),
            ("企业微信历史聊天图片本地缓存", "WeCom Chat Image Local Cache"),
            ("企业微信历史聊天视频本地缓存", "WeCom Chat Video Local Cache"),
            ("企业微信历史接收办公文件缓存", "WeCom Received Office Files Cache"),
            ("微信内置网页与小程序缓存", "WeChat Web & Mini-Program Cache"),
            ("微信运行诊断日志", "WeChat Diagnostic Logs"),
            ("应用内核缓存 · ", "App Engine Cache · "),
            ("WebKit 离线网页缓存 · ", "WebKit Offline Web Cache · "),
            ("系统缓存 · ", "App Cache · "),
            ("运行日志 · ", "App Logs · "),
            ("闲置项目依赖/构建", "Stale Project Build/Deps"),
            ("pnpm 全局虚拟存储无引用包裁剪", "pnpm Unreferenced Store Prune"),
            ("Apple Swift / Clang 编译模块缓存", "Apple Swift / Clang Module Cache"),
            ("macOS Python 字节码缓存", "macOS Python Bytecode Cache"),
        ]
        for it in items:
            for zh_p, en_p in _zh_en_prefixes:
                if it.title.startswith(zh_p):
                    it.title = en_p + it.title[len(zh_p):]
                    break

    # Sort by tier (L1 -> L2 -> L3) then size descending
    tier_order = {"L1": 0, "L2": 1, "L3": 2}
    items.sort(key=lambda it: (tier_order.get(it.tier, 9), -it.size_bytes, it.id))

    tier_totals = {"L1": 0, "L2": 0, "L3": 0}
    for it in items:
        tier_totals[it.tier] = tier_totals.get(it.tier, 0) + it.size_bytes

    manifest = {
        "generated_at": dt.datetime.now().isoformat(timespec="seconds"),
        "generated_epoch": int(time.time()),
        "categories": selected,
        "min_mb": args.min_mb,
        "disk": get_disk_stats("/"),
        "tier_totals_bytes": tier_totals,
        "items": [asdict(it) for it in items],
        "permission_skipped_count": len(set(perm_errors)),
        "permission_skipped_sample": sorted(set(perm_errors))[:15],
    }

    atomic_write_text(MANIFEST_FILE, json.dumps(manifest, indent=2, ensure_ascii=False))

    if args.json:
        print(json.dumps(manifest, indent=2, ensure_ascii=False))
        return 0

    print(f"# macOS Cleanup Scan Report (min >= {args.min_mb} MB)")
    print(f"- **Available Disk Space**: {format_bytes(int(manifest['disk']['available_bytes']))}")
    print(f"- **L1 (Safe)**: {format_bytes(tier_totals['L1'])} | **L2 (Review)**: {format_bytes(tier_totals['L2'])} | **L3 (Advisory Only)**: {format_bytes(tier_totals['L3'])}")
    print(f"- **Manifest Saved**: `{MANIFEST_FILE}`")
    print()

    for tier, label in [
        ("L1", "L1 — Safe Candidates (Low Risk)"),
        ("L2", "L2 — Review Candidates (Confirm Before Cleaning)"),
        ("L3", "L3 — Advisory Only (High Risk / Manual Inspection)"),
    ]:
        t_items = [it for it in items if it.tier == tier]
        print(f"## {label} ({len(t_items)} items, {format_bytes(tier_totals[tier])})")
        if not t_items:
            print("_No items above threshold._\n")
            continue
        print("| ID | Category | Size | Running | Title | Path / Command | Notes |")
        print("| :--- | :--- | ---: | :---: | :--- | :--- | :--- |")
        for it in t_items:
            target = " ".join(it.command) if it.command else (it.target_path or "-")
            run_flag = "YES" if it.running else "no"
            size_str = format_bytes(it.size_bytes) if it.size_bytes > 0 else "CLI"
            print(f"| `{it.id}` | {it.category} | {size_str} | {run_flag} | {it.title} | `{target}` | {it.note} |")
        print()

    if perm_errors:
        uniq = sorted(set(perm_errors))
        print(f"> TCC Notice: {len(uniq)} protected paths were skipped gracefully (e.g., `{uniq[0]}`).")
    return 0


def move_to_trash(target: Path) -> Path:
    TRASH_DIR.mkdir(parents=True, exist_ok=True)
    ts = dt.datetime.now().strftime("%Y%m%d-%H%M%S")
    dest = TRASH_DIR / f"{target.name}"
    if dest.exists() or dest.is_symlink():
        dest = TRASH_DIR / f"{target.stem}-{ts}{target.suffix}"
        counter = 1
        while dest.exists() or dest.is_symlink():
            dest = TRASH_DIR / f"{target.stem}-{ts}-{counter}{target.suffix}"
            counter += 1
    shutil.move(str(target), str(dest))
    return dest


_CLEAN_PAUSED = False
_CLEAN_CANCELLED = False
_PROGRESS_STDERR = False
_CURRENT_PROG_CTX: Dict[str, object] = {}


def _emit_clean_progress(payload: Dict[str, object]) -> None:
    if not _PROGRESS_STDERR:
        return
    try:
        sys.stderr.write("__MG_PROG__" + json.dumps(payload, ensure_ascii=False) + "\n")
        sys.stderr.flush()
    except Exception:
        pass


def _handle_sig_pause(signum: int, frame: object) -> None:
    global _CLEAN_PAUSED
    _CLEAN_PAUSED = True
    _emit_clean_progress({"phase": "paused"})


def _handle_sig_resume(signum: int, frame: object) -> None:
    global _CLEAN_PAUSED
    _CLEAN_PAUSED = False
    _emit_clean_progress({"phase": "resumed"})


def _handle_sig_cancel(signum: int, frame: object) -> None:
    global _CLEAN_CANCELLED, _CLEAN_PAUSED
    _CLEAN_CANCELLED = True
    _CLEAN_PAUSED = False
    _emit_clean_progress({"phase": "stopping"})


def _wait_if_paused_or_cancelled() -> bool:
    while _CLEAN_PAUSED and not _CLEAN_CANCELLED:
        time.sleep(0.05)
    return _CLEAN_CANCELLED


def _safe_rmtree_nofollow(root_path: str) -> None:
    """Recursively delete a real directory without ever following symlinks or crossing UID boundaries."""
    my_uid = os.getuid()
    st = os.lstat(root_path)
    if st.st_uid != my_uid:
        raise PermissionError(f"refusing removal of uid {st.st_uid} entry: {root_path}")
    if stat.S_ISLNK(st.st_mode) or not stat.S_ISDIR(st.st_mode):
        os.unlink(root_path)
        return
    with os.scandir(root_path) as it:
        entries = list(it)
    for entry in entries:
        est = os.lstat(entry.path)
        if est.st_uid != my_uid:
            raise PermissionError(f"refusing removal of uid {est.st_uid} entry: {entry.path}")
        if stat.S_ISLNK(est.st_mode) or not stat.S_ISDIR(est.st_mode):
            os.unlink(entry.path)
        else:
            _safe_rmtree_nofollow(entry.path)
    os.rmdir(root_path)


def clean_path_target(path_str: str, action_type: str, mode: str) -> Tuple[bool, str]:
    my_uid = os.getuid()
    try:
        st = os.lstat(path_str)
    except FileNotFoundError:
        return True, "already removed"
    except OSError as exc:
        return False, str(exc)

    if st.st_uid != my_uid:
        return False, f"BLOCKED: target owned by uid {st.st_uid}, expected {my_uid}"

    is_symlink_target = stat.S_ISLNK(st.st_mode)
    if is_symlink_target and action_type == "path_contents":
        return False, "BLOCKED: refusing path_contents traversal on symlink directory"

    is_trash_target = (not is_symlink_target) and (os.path.realpath(path_str) == str(TRASH_DIR))
    if not is_symlink_target:
        forbidden, reason = is_forbidden_path(path_str, allow_trash_root=is_trash_target)
        if forbidden:
            return False, f"BLOCKED by L4 guardrail: {reason}"
    else:
        # For path_item on a symlink itself, verify the parent directory is not forbidden
        parent_forb, parent_reason = is_forbidden_path(os.path.dirname(os.path.abspath(path_str)) + "/__symlink_probe__")
        if parent_forb:
            return False, f"BLOCKED by L4 guardrail: {parent_reason}"

    target = Path(path_str)
    # Emptying Trash itself cannot move into Trash; always remove contents
    effective_mode = "delete" if is_trash_target else mode

    try:
        if action_type == "path_contents":
            if not stat.S_ISDIR(st.st_mode):
                return False, "expected real directory for path_contents"
            moved_or_deleted = 0
            errors: List[str] = []
            with os.scandir(path_str) as it:
                children = [Path(e.path) for e in it]
            total_children = len(children)
            report_step = max(1, total_children // 16) if total_children >= 8 else 0
            base_done = int(_CURRENT_PROG_CTX.get("done_bytes", 0))
            item_est = int(_CURRENT_PROG_CTX.get("item_bytes", 0))
            tot_est = int(_CURRENT_PROG_CTX.get("total_bytes", 0))

            for c_idx, child in enumerate(children):
                if _wait_if_paused_or_cancelled():
                    return moved_or_deleted > 0, f"stopped safely after {moved_or_deleted} entries"
                try:
                    cst = os.lstat(child)
                except FileNotFoundError:
                    continue
                except OSError as exc:
                    errors.append(f"{child.name}: {exc}")
                    continue
                if cst.st_uid != my_uid:
                    errors.append(f"skipped uid {cst.st_uid} entry {child.name}")
                    continue
                child_is_link = stat.S_ISLNK(cst.st_mode)
                if not child_is_link:
                    c_forb, c_reason = is_forbidden_path(str(child))
                    if c_forb:
                        errors.append(f"skipped protected child {child.name}: {c_reason}")
                        continue
                try:
                    if effective_mode == "trash" and not child_is_link:
                        move_to_trash(child)
                    else:
                        if child_is_link or not stat.S_ISDIR(cst.st_mode):
                            os.unlink(child)
                        else:
                            _safe_rmtree_nofollow(str(child))
                    moved_or_deleted += 1
                except Exception as exc:
                    errors.append(f"{child.name}: {exc}")

                if report_step > 0 and ((c_idx + 1) % report_step == 0):
                    frac = min(0.96, float(c_idx + 1) / float(max(1, total_children)))
                    _emit_clean_progress({
                        "phase": "subprogress",
                        "done_bytes": base_done + int(item_est * frac),
                        "total_bytes": tot_est,
                        "sub_fraction": round(frac, 3),
                    })

            if errors:
                return moved_or_deleted > 0, f"processed {moved_or_deleted} entries with errors: {'; '.join(errors[:3])}"
            return True, f"{'moved to Trash' if effective_mode == 'trash' else 'deleted'} {moved_or_deleted} entries"

        if action_type == "path_item":
            if _wait_if_paused_or_cancelled():
                return False, "stopped before item removal"
            if effective_mode == "trash" and not is_symlink_target:
                dest = move_to_trash(target)
                return True, f"moved to Trash -> {dest.name}"
            if is_symlink_target or not stat.S_ISDIR(st.st_mode):
                os.unlink(path_str)
            else:
                _safe_rmtree_nofollow(path_str)
            return True, "permanently deleted"

        return False, f"unsupported action_type: {action_type}"
    except Exception as exc:
        return False, str(exc)


def append_audit_log(record: Dict[str, object]) -> None:
    try:
        ensure_config_dir()
        if AUDIT_FILE.exists() and not AUDIT_FILE.is_symlink():
            if AUDIT_FILE.stat().st_size > 1_500_000:
                tail_lines = AUDIT_FILE.read_text(encoding="utf-8", errors="ignore").splitlines()[-400:]
                atomic_write_text(AUDIT_FILE, "\n".join(tail_lines) + "\n")
        with AUDIT_FILE.open("a", encoding="utf-8") as f:
            f.write(json.dumps(record, ensure_ascii=False) + "\n")
    except OSError:
        pass


def cmd_clean(args: argparse.Namespace) -> int:
    if not MANIFEST_FILE.exists():
        print("Error: no scan manifest found. Run `scan` first.", file=sys.stderr)
        return 2

    try:
        manifest = json.loads(MANIFEST_FILE.read_text(encoding="utf-8"))
        if not isinstance(manifest, dict):
            raise ValueError("manifest root must be object")
    except Exception as exc:
        print(f"Error: corrupt or empty scan manifest ({exc}). Run `scan` again.", file=sys.stderr)
        return 2

    if not getattr(args, "allow_stale_manifest", False):
        gen_epoch = int(manifest.get("generated_epoch") or 0)
        if gen_epoch <= 0:
            try:
                gen_epoch = int(MANIFEST_FILE.stat().st_mtime)
            except OSError:
                gen_epoch = 0
        if gen_epoch <= 0 or (int(time.time()) - gen_epoch) > MANIFEST_MAX_AGE_SEC:
            print("Error: scan manifest has expired (> 60m old). Run `scan` again for fresh verification.", file=sys.stderr)
            return 2

    by_id = {it["id"]: it for it in manifest.get("items", []) if isinstance(it, dict) and "id" in it}

    requested_ids = [x.strip() for x in args.ids.split(",") if x.strip()]
    if not requested_ids:
        print("Error: --ids must contain at least one scan item ID.", file=sys.stderr)
        return 2

    whitelist = load_whitelist()
    running_procs = get_running_processes()
    active_builds = detect_active_build_families()
    is_dry_run = args.dry_run or not args.confirm
    lock_fd = None if is_dry_run else try_acquire_lock_fd()
    if not is_dry_run and lock_fd is None:
        print("Error: another cleanup is currently running (cleaner.lock held).", file=sys.stderr)
        return 3

    global _CLEAN_PAUSED, _CLEAN_CANCELLED, _PROGRESS_STDERR, _CURRENT_PROG_CTX
    _CLEAN_PAUSED = False
    _CLEAN_CANCELLED = False
    _PROGRESS_STDERR = bool(getattr(args, "progress_stderr", False))
    if _PROGRESS_STDERR:
        signal.signal(signal.SIGUSR1, _handle_sig_pause)
        signal.signal(signal.SIGUSR2, _handle_sig_resume)
        signal.signal(signal.SIGTERM, _handle_sig_cancel)
        signal.signal(signal.SIGINT, _handle_sig_cancel)

    before_disk = get_disk_stats("/")
    results: List[Dict[str, object]] = []
    total_count = len(requested_ids)
    total_req_bytes = sum(int(by_id[i].get("size_bytes", 0)) for i in requested_ids if i in by_id)
    cum_done_bytes = 0

    for idx, item_id in enumerate(requested_ids):
        if _wait_if_paused_or_cancelled():
            break
        item = by_id.get(item_id)
        if not item:
            results.append({"id": item_id, "status": "error", "detail": "ID not found in last_scan.json"})
            continue

        item_bytes = int(item.get("size_bytes", 0))
        item_cat = str(item.get("category", "caches"))
        _CURRENT_PROG_CTX = {
            "done_bytes": cum_done_bytes,
            "item_bytes": item_bytes,
            "total_bytes": total_req_bytes,
        }
        _emit_clean_progress({
            "phase": "item_start",
            "index": idx + 1,
            "total": total_count,
            "id": item_id,
            "title": str(item.get("title", item_id)),
            "category": item_cat,
            "item_bytes": item_bytes,
            "done_bytes": cum_done_bytes,
            "total_bytes": total_req_bytes,
        })

        if item["tier"] == "L3" or item["action_type"] == "advisory":
            results.append({
                "id": item_id,
                "status": "blocked",
                "detail": "L3 Advisory items cannot be auto-deleted; inspect and handle manually",
            })
            continue

        target_path = item.get("target_path")
        if target_path and is_whitelisted(target_path, whitelist):
            results.append({"id": item_id, "status": "skipped", "detail": "matched user whitelist"})
            continue

        # Live re-check for active build toolchain & strict running guard
        live_matches = match_running_app(item.get("running_matches") or [], running_procs) if item.get("running_matches") else []
        is_currently_running = bool(item.get("running")) or bool(live_matches)
        if is_currently_running and bool(item.get("strict_running_guard")):
            results.append({
                "id": item_id,
                "status": "skipped",
                "detail": f"strict running guard ({', '.join(live_matches or item.get('running_matches', []))}); quit app before cleaning",
            })
            continue

        temp_scan_item = ScanItem(
            id=str(item.get("id", item_id)),
            category=item_cat,
            tier=str(item.get("tier", "L1")),
            title=str(item.get("title", item_id)),
            size_bytes=item_bytes,
            action_type=str(item.get("action_type", "path_contents")),
            target_path=target_path,
        )
        build_block = is_item_blocked_by_active_build(temp_scan_item, active_builds)
        if build_block:
            results.append({
                "id": item_id,
                "status": "skipped",
                "detail": f"protected while active build/dev runtime running ({build_block})",
            })
            continue

        if is_currently_running and not args.include_running:
            results.append({
                "id": item_id,
                "status": "skipped",
                "detail": f"app appears running ({', '.join(live_matches or item.get('running_matches', []))}); quit app or pass --include-running",
            })
            continue

        if target_path and item["action_type"] in ("path_contents", "path_item"):
            is_trash_target = os.path.realpath(target_path) == str(TRASH_DIR)
            forb, reason = is_forbidden_path(target_path, allow_trash_root=is_trash_target)
            if forb:
                results.append({"id": item_id, "status": "blocked", "detail": f"L4 guardrail: {reason}"})
                continue

        if is_dry_run:
            action_desc = (
                f"run `{' '.join(item['command'])}`"
                if item["action_type"] == "native_cmd"
                else f"{args.mode} ({item['action_type']}) -> {target_path}"
            )
            results.append({
                "id": item_id,
                "status": "dry_run",
                "title": item["title"],
                "estimated_bytes": item["size_bytes"],
                "detail": f"WOULD {action_desc}",
            })
            continue

        # Execute confirmed action
        if item["action_type"] == "native_cmd":
            cmd = item.get("command") or []
            if not cmd:
                results.append({"id": item_id, "status": "error", "detail": "missing command"})
                continue
            rc, out, err = run_cmd_capture(cmd, timeout=180)
            st = "ok" if rc == 0 else "error"
            results.append({
                "id": item_id,
                "status": st,
                "title": item["title"],
                "estimated_bytes": item["size_bytes"],
                "detail": (out or err or f"exit code {rc}")[:300],
            })
        else:
            ok, detail = clean_path_target(target_path, item["action_type"], args.mode)
            st = "ok" if ok else "error"
            results.append({
                "id": item_id,
                "status": st,
                "title": item["title"],
                "estimated_bytes": item["size_bytes"],
                "detail": detail,
            })

        if results and results[-1].get("status") == "ok":
            cum_done_bytes += item_bytes
        _emit_clean_progress({
            "phase": "item_done",
            "index": idx + 1,
            "total": total_count,
            "id": item_id,
            "category": item_cat,
            "status": results[-1].get("status", "ok") if results else "ok",
            "done_bytes": cum_done_bytes,
            "total_bytes": total_req_bytes,
        })
        if _CLEAN_CANCELLED:
            break

    after_disk = get_disk_stats("/")
    delta_avail = int(after_disk["available_bytes"]) - int(before_disk["available_bytes"])

    summary = {
        "timestamp": dt.datetime.now().isoformat(timespec="seconds"),
        "dry_run": is_dry_run,
        "cancelled": _CLEAN_CANCELLED,
        "mode": args.mode,
        "before_available_bytes": before_disk["available_bytes"],
        "after_available_bytes": after_disk["available_bytes"],
        "delta_available_bytes": delta_avail,
        "results": results,
    }

    if not is_dry_run and results:
        append_audit_log(summary)

    if args.json:
        release_lock_fd(lock_fd)
        print(json.dumps(summary, indent=2, ensure_ascii=False))
        return 0

    header = "## Cleanup Dry-Run Preview (No Changes Made)" if is_dry_run else "## Cleanup Execution Result"
    print(header)
    if not args.confirm and not args.dry_run:
        print("> Note: `--confirm` was not passed; automatically ran in safe dry-run mode.")
    print()
    print("| ID | Status | Est. Size | Detail |")
    print("| :--- | :--- | ---: | :--- |")
    for r in results:
        est = format_bytes(int(r.get("estimated_bytes", 0))) if r.get("estimated_bytes") else "-"
        print(f"| `{r['id']}` | **{r['status']}** | {est} | {r['detail']} |")
    print()
    if not is_dry_run:
        print(f"- **Available Before**: {format_bytes(int(before_disk['available_bytes']))}")
        print(f"- **Available After**: {format_bytes(int(after_disk['available_bytes']))} (Δ {format_bytes(delta_avail)})")
        if args.mode == "trash":
            print("- _Tip_: Items moved to `~/.Trash` remain recoverable and still occupy disk blocks until Trash is emptied.")
        print(f"- **Audit Log**: `{AUDIT_FILE}`")
    release_lock_fd(lock_fd)
    return 0


def cmd_quick_clean(args: argparse.Namespace) -> int:
    """
    One-click cleanup tailored to user's saved cleanup habit:
    - Scans caches, logs, browsers/Electron, IM (WeChat/Feishu/WeWork safe caches & logs),
      dev tools (npm/uv/pip/brew/Xcode DerivedData/Codex .tmp&cache/unreferenced Playwright revisions),
      and system caches. Trash and downloaded installers require manual review.
    - Automatically executes eligible L1 + L2 items in permanent delete mode (--mode delete),
      including normal running-app caches, while STRICTLY:
        1) Skipping items with strict_running_guard=True when running (e.g. WeWork cefcache/Log if 企业微信 is open)
        2) Respecting L4 hardcoded forbidden paths & user whitelist (active ms-playwright stays protected)
        3) Never auto-deleting L3 advisory items (user files, orphan AppSupport, AI models, iOS backups)
    """
    min_bytes = max(args.min_mb, 0) * 1024 * 1024
    lock_fd = None if args.dry_run else try_acquire_lock_fd()
    if not args.dry_run and lock_fd is None:
        print("Error: another cleanup is currently running (cleaner.lock held).", file=sys.stderr)
        return 3
    running_procs = get_running_processes()
    whitelist = load_whitelist()
    perm_errors: List[str] = []

    items: List[ScanItem] = []
    items.extend(scan_user_caches(min_bytes, running_procs, whitelist, perm_errors))
    items.extend(scan_logs(min_bytes, whitelist, perm_errors))
    items.extend(scan_browsers_and_electron(min_bytes, running_procs, whitelist, perm_errors))
    items.extend(scan_im_apps(min_bytes, running_procs, whitelist, perm_errors))
    items.extend(scan_dev_tools(min_bytes, running_procs, whitelist, perm_errors))
    items.extend(scan_system_and_media(min_bytes, whitelist, perm_errors))
    snaps = scan_snapshots()
    items.extend(snaps)

    tier_order = {"L1": 0, "L2": 1, "L3": 2}
    items.sort(key=lambda it: (tier_order.get(it.tier, 9), -it.size_bytes, it.id))

    before_disk = get_disk_stats("/")
    results: List[Dict[str, object]] = []
    advisory_notes: List[Dict[str, object]] = []
    active_builds = detect_active_build_families()

    for it in items:
        if it.tier == "L3" or it.action_type == "advisory":
            advisory_notes.append({"id": it.id, "title": it.title, "size_bytes": it.size_bytes, "note": it.note})
            continue
        build_block = is_item_blocked_by_active_build(it, active_builds)
        if build_block:
            results.append({
                "id": it.id,
                "title": it.title,
                "status": "skipped",
                "estimated_bytes": it.size_bytes,
                "detail": f"protected while active build/dev runtime running ({build_block})",
            })
            continue
        if not it.quick_eligible:
            results.append({
                "id": it.id,
                "title": it.title,
                "status": "skipped",
                "estimated_bytes": it.size_bytes,
                "detail": f"excluded from quick-clean ({it.note})",
            })
            continue

        # Allow smart unreferenced Playwright revisions even when ms-playwright root is whitelisted
        bypass_wl = it.id.startswith("dev_pw_orphan_")
        if it.target_path and (not bypass_wl) and is_whitelisted(it.target_path, whitelist):
            results.append({
                "id": it.id,
                "title": it.title,
                "status": "skipped",
                "estimated_bytes": it.size_bytes,
                "detail": "matched user whitelist",
            })
            continue

        if it.running and it.strict_running_guard:
            results.append({
                "id": it.id,
                "title": it.title,
                "status": "skipped",
                "estimated_bytes": it.size_bytes,
                "detail": f"strict running guard ({', '.join(it.running_matches)}); quit app to clean",
            })
            continue

        if it.target_path and it.action_type in ("path_contents", "path_item"):
            forb, reason = is_forbidden_path(it.target_path, allow_trash_root=False)
            if forb:
                results.append({
                    "id": it.id,
                    "title": it.title,
                    "status": "blocked",
                    "estimated_bytes": it.size_bytes,
                    "detail": f"L4 guardrail: {reason}",
                })
                continue

        if args.dry_run:
            action_desc = (
                f"run `{' '.join(it.command or [])}`"
                if it.action_type == "native_cmd"
                else f"delete ({it.action_type}) -> {it.target_path}"
            )
            results.append({
                "id": it.id,
                "title": it.title,
                "status": "dry_run",
                "estimated_bytes": it.size_bytes,
                "detail": f"WOULD {action_desc}",
            })
            continue

        if it.action_type == "native_cmd":
            cmd = it.command or []
            rc, out, err = run_cmd_capture(cmd, timeout=180)
            results.append({
                "id": it.id,
                "title": it.title,
                "status": "ok" if rc == 0 else "error",
                "estimated_bytes": it.size_bytes,
                "detail": (out or err or f"exit code {rc}")[:240],
            })
        else:
            ok, detail = clean_path_target(it.target_path or "", it.action_type, "delete")
            results.append({
                "id": it.id,
                "title": it.title,
                "status": "ok" if ok else "error",
                "estimated_bytes": it.size_bytes,
                "detail": detail,
            })

    after_disk = get_disk_stats("/")
    delta_avail = int(after_disk["available_bytes"]) - int(before_disk["available_bytes"])

    summary = {
        "timestamp": dt.datetime.now().isoformat(timespec="seconds"),
        "action": "quick_clean",
        "dry_run": args.dry_run,
        "mode": "delete",
        "min_mb": args.min_mb,
        "before_available_bytes": before_disk["available_bytes"],
        "after_available_bytes": after_disk["available_bytes"],
        "delta_available_bytes": delta_avail,
        "results": results,
        "advisory_notes": advisory_notes,
        "permission_skipped_count": len(set(perm_errors)),
    }

    if not args.dry_run:
        append_audit_log(summary)

    if args.json:
        release_lock_fd(lock_fd)
        print(json.dumps(summary, indent=2, ensure_ascii=False))
        return 0

    header = "# macOS Quick Clean — Dry-Run Preview" if args.dry_run else "# macOS Quick Clean — Execution Report"
    print(header)
    ok_items = [r for r in results if r["status"] in ("ok", "dry_run")]
    skip_items = [r for r in results if r["status"] not in ("ok", "dry_run")]
    est_total = sum(int(r.get("estimated_bytes", 0)) for r in ok_items)
    print(f"- **Available Before**: {format_bytes(int(before_disk['available_bytes']))}")
    if not args.dry_run:
        print(f"- **Available After**: **{format_bytes(int(after_disk['available_bytes']))}** (Δ {format_bytes(delta_avail)})")
        print(f"- **Audit Log**: `{AUDIT_FILE}`")
    else:
        print(f"- **Estimated Reclaimable**: {format_bytes(est_total)} ({len(ok_items)} items)")
    print()

    if ok_items:
        print(f"## {'Planned' if args.dry_run else 'Cleaned'} Items ({len(ok_items)})")
        print("| ID | Status | Est. Size | Title | Detail |")
        print("| :--- | :---: | ---: | :--- | :--- |")
        for r in ok_items:
            est = format_bytes(int(r.get("estimated_bytes", 0))) if r.get("estimated_bytes") else "CLI"
            print(f"| `{r['id']}` | **{r['status']}** | {est} | {r['title']} | {r['detail']} |")
        print()
    else:
        print("_No eligible junk items >= threshold found._\n")

    if skip_items:
        print(f"## Skipped / Guarded Items ({len(skip_items)})")
        for r in skip_items:
            est = format_bytes(int(r.get("estimated_bytes", 0))) if r.get("estimated_bytes") else "-"
            print(f"- `{r['id']}` ({est}) {r['title']}: {r['detail']}")
        print()

    if advisory_notes:
        print(f"## Advisory Only (Untouched, {len(advisory_notes)} items)")
        for a in advisory_notes:
            print(f"- `{a['id']}` ({format_bytes(int(a['size_bytes']))}) {a['title']} — {a['note']}")
        print()
    release_lock_fd(lock_fd)
    return 0


def cmd_whitelist(args: argparse.Namespace) -> int:
    entries = load_whitelist()
    if args.wl_action == "list":
        if not entries:
            print("Whitelist is empty.")
        else:
            for e in entries:
                print(e)
        return 0
    if args.wl_action == "add":
        if not args.pattern:
            print("Error: pattern required for add", file=sys.stderr)
            return 2
        if args.pattern not in entries:
            entries.append(args.pattern)
            save_whitelist(entries)
        print(f"Added to whitelist: {args.pattern}")
        return 0
    if args.wl_action == "remove":
        if not args.pattern:
            print("Error: pattern required for remove", file=sys.stderr)
            return 2
        new_entries = [e for e in entries if e != args.pattern]
        save_whitelist(new_entries)
        print(f"Removed from whitelist: {args.pattern}")
        return 0
    return 2


# ---------------------------------------------------------------------------
# Low-Disk Auto-Guard Subsystem (Hysteresis + Build Guard + Circuit Breaker)
# ---------------------------------------------------------------------------

DEFAULT_GUARD_CONFIG: Dict[str, object] = {
    "enabled": False,
    "threshold_gb": 6.0,
    "recover_gb": 6.5,
    "min_mb": 10,
    "interval_sec": 180,
    "cooldown_sec": 600,
    "circuit_breaker_min_freed_mb": 100,
    "circuit_breaker_backoff_sec": 1800,
    "include_containers": False,
    "notify": True,
}


def load_guard_config() -> Dict[str, object]:
    cfg = dict(DEFAULT_GUARD_CONFIG)
    if GUARD_CONFIG_FILE.exists():
        try:
            raw = json.loads(GUARD_CONFIG_FILE.read_text(encoding="utf-8"))
            if isinstance(raw, dict):
                threshold = raw.get("threshold_gb", 6.0)
                interval = raw.get("interval_sec", 180)
                if (type(threshold) in (float, int) and 0 < threshold < 2 ** 33
                        and type(interval) is int and interval > 0):
                    cfg.update(raw)
                    cfg["enabled"] = raw.get("enabled") is True
        except (OSError, ValueError, RecursionError):
            pass
    return cfg


def save_guard_config(cfg: Dict[str, object]) -> None:
    data = json.dumps(cfg, indent=2, ensure_ascii=False, allow_nan=False) + "\n"
    if not atomic_write_text(GUARD_CONFIG_FILE, data, inplace_fallback=False):
        raise OSError("Could not write automatic cleanup settings")


def load_guard_state() -> Dict[str, object]:
    if GUARD_STATE_FILE.exists():
        try:
            raw = json.loads(GUARD_STATE_FILE.read_text(encoding="utf-8"))
            if isinstance(raw, dict):
                return raw
        except Exception:
            pass
    return {
        "total_auto_runs": 0,
        "total_auto_freed_bytes": 0,
        "circuit_open": False,
        "circuit_until_epoch": 0,
        "cooldown_until_epoch": 0,
    }


def save_guard_state(state: Dict[str, object]) -> None:
    if not atomic_write_text(GUARD_STATE_FILE, json.dumps(state, indent=2, ensure_ascii=False) + "\n"):
        raise OSError("Could not write automatic cleanup state")


def send_macos_notification(title: str, subtitle: str, message: str, is_alert: bool = False) -> None:
    """Display native Apple-style top-right vibrancy banner (clickable to open Cleanup History)."""
    if GUARD_UI_BIN.exists():
        cmd = [str(GUARD_UI_BIN), "--banner", "--title", title, "--subtitle", message]
        if is_alert:
            cmd.append("--alert")
        try:
            subprocess.Popen(
                cmd,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                stdin=subprocess.DEVNULL,
                start_new_session=True,
            )
            return
        except Exception:
            pass
    def esc(s: str) -> str:
        return s.replace("\\", "\\\\").replace('"', '\\"')
    script = f'display notification "{esc(message)}" with title "{esc(title)}" subtitle "{esc(subtitle)}"'
    run_cmd_capture(["/usr/bin/osascript", "-e", script], timeout=5)


def detect_active_build_families() -> Set[str]:
    """Detect active package managers / compilers / dev workspaces (including bun.exe, node builders & Orca) so automated cleanup never wipes active toolchain caches."""
    rc, out, _ = run_cmd_capture(["/bin/ps", "-axo", "command="], timeout=5)
    if rc != 0:
        return set()
    active: Set[str] = set()
    js_tokens = (
        "bun.exe", "/bin/bun", "pnpm", "/npm", "yarn", "node-gyp",
        "electron-builder", "electron-packager", "electron-vite",
        "/vite", "vitest", "esbuild", "swc", "/orca/",
    )
    for line in out.splitlines():
        low = line.strip().lower()
        if not low:
            continue
        first_bin = os.path.basename(low.split()[0]) if low.split() else ""
        if first_bin in ("pnpm", "npm", "yarn", "bun", "bun.exe", "node-gyp", "electron-builder") or any(tok in low for tok in js_tokens):
            active.add("js_pkg")
        if first_bin == "brew" or "/bin/brew " in low:
            active.add("brew")
        if first_bin in ("uv", "pip", "pip3") or " uv " in low:
            active.add("py_pkg")
        if first_bin in ("cargo", "rustc"):
            active.add("rust")
        if first_bin in ("xcodebuild", "swift-build", "swift-package", "swiftc", "swift-frontend", "clang"):
            active.add("apple_build")
    return active


def is_item_blocked_by_active_build(item: ScanItem, active_builds: Set[str]) -> Optional[str]:
    if not active_builds:
        return None
    tp = (item.target_path or "").lower()
    if "js_pkg" in active_builds:
        js_cache_tokens = (
            "/caches/pnpm", "/caches/npm", "/caches/yarn", "/caches/bun",
            "/caches/electron", "/caches/node-gyp", "swc-native",
            "/caches/typescript", "/caches/esbuild", "/caches/turbo",
            "/caches/vite", "/caches/ms-playwright", "/.npm/", "/.cache/node",
        )
        if item.id in ("dev_pnpm", "dev_npm", "dev_npm_cacache", "dev_node_cache", "dev_bun_cache") or any(
            tok in tp for tok in js_cache_tokens
        ):
            return "active JS/Bun/Electron/Orca runtime or build running"
    if "brew" in active_builds and (item.id == "dev_brew" or "/caches/homebrew" in tp):
        return "active Homebrew process running"
    if "py_pkg" in active_builds and (item.id in ("dev_uv", "dev_pip") or "/caches/uv" in tp or "/caches/pip" in tp):
        return "active uv/pip process running"
    if "rust" in active_builds and item.id == "dev_cargo_cache":
        return "active Cargo/Rust build running"
    if "apple_build" in active_builds and (
        item.id in ("dev_xcode_derived", "dev_xcode_simulators")
        or item.id.startswith("dev_darwin_clang_cache")
        or "org.swift.swiftpm" in tp
        or "/clang/modulecache" in tp
    ):
        return "active Xcode/Swift/Clang build running"
    return None


def is_auto_guard_eligible(item: ScanItem, include_containers: bool) -> Tuple[bool, str]:
    """Strict unattended filter: never empty Trash, never delete ~/Downloads files, optional Container TCC isolation."""
    if item.tier == "L3" or item.action_type == "advisory":
        return False, "L3 advisory"
    if not item.quick_eligible:
        return False, "not quick_eligible"
    if item.id == "sys_trash" or item.id.startswith("sys_installer_"):
        return False, "protected in unattended mode (Trash / Downloads)"
    if not include_containers and item.target_path:
        containers_prefix = str(HOME / "Library" / "Containers") + "/"
        if os.path.realpath(item.target_path).startswith(containers_prefix):
            return False, "Containers skipped in background mode (TCC popup prevention)"
    return True, ""


def fast_available_bytes(mount_point: str = "/") -> int:
    st = os.statvfs(mount_point)
    return int(st.f_bavail) * int(st.f_frsize)


def execute_auto_guard_check(
    force: bool = False,
    dry_run: bool = False,
    quiet: bool = False,
    threshold_override_gb: Optional[float] = None,
) -> Dict[str, object]:
    cfg = load_guard_config()
    # A forced check may skip a threshold, but cannot grant permission.
    if cfg.get("enabled") is not True:
        return {"action": "guard_check", "status": "paused", "available_bytes": fast_available_bytes("/")}
    state = load_guard_state()
    now_epoch = int(time.time())
    now_iso = dt.datetime.now().isoformat(timespec="seconds")

    threshold_gb = float(threshold_override_gb if threshold_override_gb is not None else cfg.get("threshold_gb", 6.0))
    recover_gb = max(float(cfg.get("recover_gb", 6.5)), threshold_gb + 0.3)
    threshold_bytes = int(threshold_gb * (1024 ** 3))
    recover_bytes = int(recover_gb * (1024 ** 3))

    before_avail = fast_available_bytes("/")
    state["last_check_at"] = now_iso
    state["last_available_bytes"] = before_avail

    # Sync with C gatekeeper: clear circuit-breaker / cooldown ONLY when disk genuinely recovered >= recover_gb
    # or mute file was explicitly removed. While circuit_open is active (no cleanable cache left on disk),
    # do NOT break backoff just because an active project/build wrote more files (prevents infinite scan churn!).
    last_after = int(state.get("last_after_bytes", 0))
    is_cb_active = bool(state.get("circuit_open")) and (now_epoch < int(state.get("circuit_until_epoch", 0)))
    dropped_sharply_in_cooldown = (not is_cb_active) and (last_after > 0) and ((last_after - before_avail) >= 1536 * 1024 * 1024)
    gate_unmuted = cfg.get("enabled", False) and (not GUARD_MUTE_FILE.exists()) and (not is_cb_active)
    if not dry_run and (before_avail >= recover_bytes or gate_unmuted or dropped_sharply_in_cooldown):
        if state.get("circuit_open") or int(state.get("cooldown_until_epoch", 0)) > now_epoch:
            state["circuit_open"] = False
            state["circuit_until_epoch"] = 0
            state["circuit_reason"] = ""
            state["cooldown_until_epoch"] = 0

    if before_avail >= threshold_bytes and not force:
        state["last_status"] = "healthy"
        if not dry_run:
            save_guard_state(state)
            sync_guard_mute_file(cfg, state)
        return {"action": "guard_check", "status": "healthy", "available_bytes": before_avail, "threshold_bytes": threshold_bytes}

    if not force:
        if state.get("circuit_open") and now_epoch < int(state.get("circuit_until_epoch", 0)):
            state["last_status"] = "skipped_circuit_breaker"
            if not dry_run:
                save_guard_state(state)
                sync_guard_mute_file(cfg, state)
            return {
                "action": "guard_check",
                "status": "skipped_circuit_breaker",
                "available_bytes": before_avail,
                "circuit_until_epoch": state.get("circuit_until_epoch", 0),
                "reason": state.get("circuit_reason", ""),
            }
        if now_epoch < int(state.get("cooldown_until_epoch", 0)):
            state["last_status"] = "skipped_cooldown"
            if not dry_run:
                save_guard_state(state)
                sync_guard_mute_file(cfg, state)
            return {
                "action": "guard_check",
                "status": "skipped_cooldown",
                "available_bytes": before_avail,
                "cooldown_until_epoch": state.get("cooldown_until_epoch", 0),
            }

    lock_fd = None if dry_run else try_acquire_lock_fd()
    if not dry_run and lock_fd is None:
        return {"action": "guard_check", "status": "skipped_locked", "available_bytes": before_avail}

    try:
        min_bytes = max(int(cfg.get("min_mb", 10)), 0) * 1024 * 1024
        include_containers = bool(cfg.get("include_containers", False))
        running_procs = get_running_processes()
        active_builds = detect_active_build_families()
        whitelist = load_whitelist()
        perm_errors: List[str] = []

        items: List[ScanItem] = []
        items.extend(scan_user_caches(min_bytes, running_procs, whitelist, perm_errors, include_containers=include_containers))
        items.extend(scan_logs(min_bytes, whitelist, perm_errors))
        items.extend(scan_browsers_and_electron(min_bytes, running_procs, whitelist, perm_errors))
        items.extend(scan_im_apps(min_bytes, running_procs, whitelist, perm_errors, include_containers=include_containers))
        items.extend(scan_dev_tools(min_bytes, running_procs, whitelist, perm_errors))

        tier_order = {"L1": 0, "L2": 1, "L3": 2}
        items.sort(key=lambda it: (tier_order.get(it.tier, 9), -it.size_bytes, it.id))

        results: List[Dict[str, object]] = []
        est_cleaned_bytes = 0
        for it in items:
            ok_elig, elig_reason = is_auto_guard_eligible(it, include_containers)
            if not ok_elig:
                continue
            bypass_wl = it.id.startswith("dev_pw_orphan_")
            if it.target_path and (not bypass_wl) and is_whitelisted(it.target_path, whitelist):
                continue
            if it.running and it.strict_running_guard:
                results.append({"id": it.id, "title": it.title, "status": "skipped", "estimated_bytes": it.size_bytes, "detail": "strict running guard"})
                continue
            build_block = is_item_blocked_by_active_build(it, active_builds)
            if build_block:
                results.append({"id": it.id, "title": it.title, "status": "skipped", "estimated_bytes": it.size_bytes, "detail": build_block})
                continue
            if it.target_path and it.action_type in ("path_contents", "path_item"):
                forb, reason = is_forbidden_path(it.target_path, allow_trash_root=False)
                if forb:
                    continue
            if dry_run:
                results.append({"id": it.id, "title": it.title, "status": "dry_run", "estimated_bytes": it.size_bytes, "detail": it.target_path or " ".join(it.command or [])})
                est_cleaned_bytes += it.size_bytes
                continue
            if it.action_type == "native_cmd":
                rc, out, err = run_cmd_capture(it.command or [], timeout=180)
                status = "ok" if rc == 0 else "error"
                detail = (out or err or f"exit code {rc}")[:200]
            else:
                ok, detail = clean_path_target(it.target_path or "", it.action_type, "delete")
                status = "ok" if ok else "error"
            if status == "ok":
                est_cleaned_bytes += it.size_bytes
            results.append({"id": it.id, "title": it.title, "status": status, "estimated_bytes": it.size_bytes, "detail": detail})

        after_avail = fast_available_bytes("/")
        delta_avail = after_avail - before_avail
        attributed_freed = min(max(0, delta_avail), est_cleaned_bytes + 50 * 1024 * 1024) if est_cleaned_bytes > 0 else 0
        min_freed_bytes = int(cfg.get("circuit_breaker_min_freed_mb", 100)) * 1024 * 1024
        tripped_cb = (not dry_run) and (after_avail < threshold_bytes) and (attributed_freed < min_freed_bytes)

        summary: Dict[str, object] = {
            "timestamp": now_iso,
            "action": "auto_guard_clean",
            "forced": force,
            "dry_run": dry_run,
            "threshold_bytes": threshold_bytes,
            "before_available_bytes": before_avail,
            "after_available_bytes": after_avail,
            "delta_available_bytes": delta_avail,
            "estimated_cleaned_bytes": est_cleaned_bytes,
            "active_build_locks": sorted(active_builds),
            "circuit_breaker_tripped": tripped_cb,
            "results": results,
        }

        if not dry_run:
            append_audit_log(summary)
            state["total_auto_runs"] = int(state.get("total_auto_runs", 0)) + 1
            state["total_auto_freed_bytes"] = int(state.get("total_auto_freed_bytes", 0)) + max(0, delta_avail)
            state["last_trigger_at"] = now_iso
            state["last_before_bytes"] = before_avail
            state["last_after_bytes"] = after_avail
            state["last_delta_bytes"] = delta_avail
            if tripped_cb:
                backoff = int(cfg.get("circuit_breaker_backoff_sec", 14400))
                state["circuit_open"] = True
                state["circuit_until_epoch"] = now_epoch + backoff
                state["circuit_reason"] = f"Freed only {format_bytes(max(0, delta_avail))}; available still {format_bytes(after_avail)} < {threshold_gb:.1f} GB"
                state["last_status"] = "circuit_breaker_tripped"
            else:
                state["circuit_open"] = False
                state["circuit_until_epoch"] = 0
                state["circuit_reason"] = ""
                state["cooldown_until_epoch"] = now_epoch + int(cfg.get("cooldown_sec", 1800))
                state["last_status"] = "cleaned"
            save_guard_state(state)
            sync_guard_mute_file(cfg, state)

            if bool(cfg.get("notify", True)) and not quiet:
                if tripped_cb:
                    send_macos_notification(
                        _t("内存守护 · 磁盘几乎已满", "Memory Guard · Disk Almost Full"),
                        _t("需人工处理", "Action Required"),
                        _t(
                            f"仅余 {format_bytes(after_avail)} 可用，请检查大型文件或虚拟机",
                            f"Only {format_bytes(after_avail)} free; inspect large files or VM images",
                        ),
                        is_alert=True,
                    )
                elif delta_avail >= 20 * 1024 * 1024:
                    send_macos_notification(
                        _t("内存守护 · 存储已自动优化", "Memory Guard · Storage Auto-Optimized"),
                        _t("内存守护", "Memory Guard"),
                        _t(
                            f"已释放 {format_bytes(delta_avail)} · 当前可用 {format_bytes(after_avail)}",
                            f"Freed {format_bytes(delta_avail)} · {format_bytes(after_avail)} available",
                        ),
                        is_alert=False,
                    )
        return summary
    finally:
        release_lock_fd(lock_fd)


def build_launchd_path_env() -> str:
    candidates: List[str] = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    for p in [Path("/opt/homebrew/bin"), Path("/usr/local/bin"), HOME / ".local" / "bin", HOME / ".cargo" / "bin"]:
        if p.is_dir():
            candidates.append(str(p))
    nvm_nodes = HOME / ".nvm" / "versions" / "node"
    if nvm_nodes.exists():
        for vdir in sorted(nvm_nodes.iterdir(), reverse=True):
            b = vdir / "bin"
            if b.is_dir():
                candidates.append(str(b))
                break
    return ":".join(dict.fromkeys(candidates))


def is_guard_agent_loaded() -> bool:
    uid = os.getuid()
    rc, _, _ = run_cmd_capture(["/bin/launchctl", "print", f"gui/{uid}/{GUARD_PLIST_LABEL}"], timeout=5)
    return rc == 0


def sync_guard_mute_file(cfg: Dict[str, object], state: Dict[str, object]) -> None:
    ensure_config_dir()
    if not cfg.get("enabled", False):
        if not atomic_write_text(GUARD_MUTE_FILE, "9999999999 0\n"):
            raise OSError("Could not pause automatic cleanup")
        return
    cb_ep = int(state.get("circuit_until_epoch", 0)) if state.get("circuit_open") else 0
    cd_ep = int(state.get("cooldown_until_epoch", 0))
    until_ep = max(cb_ep, cd_ep)
    if until_ep > int(time.time()):
        # When circuit_open is active (nothing cleanable left), set retrigger_below=0 so active builds writing
        # disk blocks do NOT break the 30-min circuit-breaker backoff!
        if state.get("circuit_open"):
            retrigger_below = 0
        else:
            last_after = int(state.get("last_after_bytes", 0))
            retrigger_below = max(0, last_after - 1536 * 1024 * 1024) if last_after > 0 else 0
        if not atomic_write_text(GUARD_MUTE_FILE, f"{until_ep} {retrigger_below}\n"):
            raise OSError("Could not save automatic cleanup cooldown")
    elif GUARD_MUTE_FILE.exists() or GUARD_MUTE_FILE.is_symlink():
        try:
            GUARD_MUTE_FILE.unlink()
        except FileNotFoundError:
            pass


def compile_guard_gate_binary() -> Optional[Path]:
    # Prefer the pre-compiled, code-signed binary shipped inside /Applications/内存守护.app
    script_bundled_gate = Path(__file__).resolve().parent.parent.parent / "MacOS" / "disk_guard_gate"
    for signed_candidate in (script_bundled_gate, BUNDLED_GUARD_GATE_BIN):
        if signed_candidate.exists() and os.access(signed_candidate, os.X_OK):
            return signed_candidate
    c_src = Path(__file__).resolve().parent / "disk_guard_gate.c"
    cc_bin = "/usr/bin/cc" if Path("/usr/bin/cc").exists() else (shutil.which("cc") or "/usr/bin/clang")
    if not c_src.exists() or not Path(cc_bin).exists():
        return None
    GUARD_GATE_BIN.parent.mkdir(parents=True, exist_ok=True)
    rc, _, _ = run_cmd_capture([cc_bin, "-Os", "-Wall", str(c_src), "-o", str(GUARD_GATE_BIN)], timeout=15)
    if rc == 0 and GUARD_GATE_BIN.exists():
        os.chmod(GUARD_GATE_BIN, 0o755)
        return GUARD_GATE_BIN
    return None


def install_guard_launch_agent(cfg: Dict[str, object]) -> Tuple[bool, str]:
    ensure_config_dir()
    GUARD_PLIST_PATH.parent.mkdir(parents=True, exist_ok=True)
    script_path = str(Path(__file__).resolve())
    interval_sec = max(60, int(cfg.get("interval_sec", 300)))
    threshold_bytes = int(float(cfg.get("threshold_gb", 6.0)) * (1024 ** 3))
    recover_bytes = int(max(float(cfg.get("recover_gb", 6.5)), float(cfg.get("threshold_gb", 6.0)) + 0.3) * (1024 ** 3))

    gate_bin = compile_guard_gate_binary()
    if gate_bin:
        prog_args = [
            str(gate_bin),
            str(threshold_bytes),
            str(recover_bytes),
            str(GUARD_MUTE_FILE),
            "/usr/bin/python3",
            script_path,
        ]
        probe_desc = f"native C statvfs gate ({gate_bin.name}, Python never starts until < {cfg.get('threshold_gb')} GB)"
    else:
        prog_args = ["/usr/bin/python3", script_path, "guard", "check"]
        probe_desc = "python3 direct"

    plist_obj = {
        "Label": GUARD_PLIST_LABEL,
        "ProgramArguments": prog_args,
        "StartInterval": interval_sec,
        "RunAtLoad": True,
        "ProcessType": "Background",
        "LowPriorityIO": True,
        "Nice": 10,
        "StandardOutPath": str(GUARD_LOG_FILE),
        "StandardErrorPath": str(GUARD_LOG_FILE),
        "EnvironmentVariables": {
            "HOME": str(HOME),
            "PATH": build_launchd_path_env(),
        },
    }
    with GUARD_PLIST_PATH.open("wb") as f:
        plistlib.dump(plist_obj, f)

    uid = os.getuid()
    for legacy_plist in GUARD_PLIST_PATH.parent.glob("*.macos-disk-guard.plist"):
        if legacy_plist != GUARD_PLIST_PATH:
            run_cmd_capture(["/bin/launchctl", "bootout", f"gui/{uid}/{legacy_plist.stem}"], timeout=5)
            try:
                legacy_plist.unlink()
            except OSError:
                pass
    run_cmd_capture(["/bin/launchctl", "bootout", f"gui/{uid}/{GUARD_PLIST_LABEL}"], timeout=8)
    rc, out, err = run_cmd_capture(["/bin/launchctl", "bootstrap", f"gui/{uid}", str(GUARD_PLIST_PATH)], timeout=8)
    if rc != 0:
        return False, err or out or f"launchctl bootstrap failed ({rc})"
    if not is_guard_agent_loaded():
        return False, "Background cleanup registration could not be verified"
    return True, f"Loaded {GUARD_PLIST_LABEL} (every {interval_sec}s via {probe_desc})"


def uninstall_guard_launch_agent() -> Tuple[bool, str]:
    uid = os.getuid()
    if is_guard_agent_loaded():
        rc, out, err = run_cmd_capture(["/bin/launchctl", "bootout", f"gui/{uid}/{GUARD_PLIST_LABEL}"], timeout=8)
        if rc != 0 or is_guard_agent_loaded():
            return False, err or out or "Background cleanup is still registered"
    if GUARD_PLIST_PATH.exists():
        GUARD_PLIST_PATH.unlink()
        return True, f"Unloaded and removed {GUARD_PLIST_PATH}"
    return True, "LaunchAgent already removed"


def cmd_guard(args: argparse.Namespace) -> int:
    act = args.guard_action
    cfg = load_guard_config()
    state = load_guard_state()

    if act == "status":
        loaded = is_guard_agent_loaded()
        avail = fast_available_bytes("/")
        now_ep = int(time.time())
        cd_rem = max(0, int(state.get("cooldown_until_epoch", 0)) - now_ep)
        cb_rem = max(0, int(state.get("circuit_until_epoch", 0)) - now_ep) if state.get("circuit_open") else 0
        payload = {
            "launch_agent_loaded": loaded,
            "plist_path": str(GUARD_PLIST_PATH),
            "current_available_bytes": avail,
            "config": cfg,
            "state": state,
            "cooldown_remaining_sec": cd_rem,
            "circuit_breaker_remaining_sec": cb_rem,
        }
        if getattr(args, "json", False):
            print(json.dumps(payload, indent=2, ensure_ascii=False))
            return 0
        print("# macOS Low-Disk Auto-Guard Status")
        print(f"- **LaunchAgent**: `{'LOADED & ACTIVE' if loaded else 'NOT LOADED'}` (`{GUARD_PLIST_PATH}`)")
        print(f"- **Trigger Probe**: `{'Native C statvfs Micro-Gate (0 Python startup when >= threshold)' if GUARD_GATE_BIN.exists() else 'Python fast-path'}`")
        print(f"- **Policy State**: `{'ENABLED' if cfg.get('enabled', False) else 'PAUSED'}`")
        print(f"- **Current Available**: **{format_bytes(avail)}** (Trigger < **{cfg['threshold_gb']} GB** | Hysteresis Reset >= **{cfg['recover_gb']} GB**)")
        print(f"- **Check Interval**: `{cfg['interval_sec']}s` | **Cooldown**: `{cfg['cooldown_sec']}s` | **Container TCC Isolation**: `{'ON (Safe, no TCC popups)' if not cfg.get('include_containers') else 'OFF (Includes Containers)'}`")
        print(f"- **Circuit Breaker**: `{'OPEN (' + str(cb_rem // 60) + 'm left) — ' + str(state.get('circuit_reason', '')) if cb_rem > 0 else 'CLOSED (Normal)'}`")
        if cd_rem > 0:
            print(f"- **Cooldown Remaining**: `{cd_rem // 60}m {cd_rem % 60}s`")
        print(f"- **Lifetime Stats**: `{state.get('total_auto_runs', 0)}` auto-clean triggers, **{format_bytes(int(state.get('total_auto_freed_bytes', 0)))}** cumulative freed")
        if state.get("last_check_at"):
            print(f"- **Last Check**: `{state.get('last_check_at')}` (`{state.get('last_status', '-')}`)")
        if state.get("last_trigger_at"):
            print(f"- **Last Auto-Clean**: `{state.get('last_trigger_at')}` (Δ {format_bytes(int(state.get('last_delta_bytes', 0)))})")
        return 0

    if act == "check":
        res = execute_auto_guard_check(
            force=args.force,
            dry_run=args.dry_run,
            quiet=args.quiet,
            threshold_override_gb=args.threshold_gb,
        )
        if args.json:
            print(json.dumps(res, indent=2, ensure_ascii=False))
            return 0
        status = res.get("status")
        if status in ("healthy", "paused", "skipped_cooldown", "skipped_circuit_breaker", "skipped_locked") and not sys.stdout.isatty() and not args.verbose:
            return 0
        if res.get("action") == "auto_guard_clean":
            ts = res.get("timestamp", "")
            bef = format_bytes(int(res.get("before_available_bytes", 0)))
            aft = format_bytes(int(res.get("after_available_bytes", 0)))
            dlt = format_bytes(int(res.get("delta_available_bytes", 0)))
            est = format_bytes(int(res.get("estimated_cleaned_bytes", 0)))
            mode_tag = "[DRY-RUN] " if args.dry_run else ""
            print(f"{mode_tag}[{ts}] Auto-Guard triggered: before={bef}, after={aft} (Δ {dlt}, est_items={est}), items={len(res.get('results', []))}")
            for r in res.get("results", []):
                if r.get("status") in ("ok", "dry_run", "skipped"):
                    print(f"  - [{r['status']}] {r['id']} ({format_bytes(int(r.get('estimated_bytes', 0)))}) {r['title']}: {r['detail']}")
        else:
            print(f"Guard check: status={status}, available={format_bytes(int(res.get('available_bytes', 0)))}")
        return 0

    if act == "install":
        if args.threshold_gb is not None:
            cfg["threshold_gb"] = round(float(args.threshold_gb), 2)
            cfg["recover_gb"] = round(max(float(cfg.get("recover_gb", 6.5)), float(args.threshold_gb) + 0.5), 2)
        if args.recover_gb is not None:
            cfg["recover_gb"] = round(float(args.recover_gb), 2)
        if args.interval_sec is not None:
            cfg["interval_sec"] = max(60, int(args.interval_sec))
        if args.cooldown_sec is not None:
            cfg["cooldown_sec"] = max(60, int(args.cooldown_sec))
        if args.include_containers is not None:
            cfg["include_containers"] = bool(args.include_containers)
        if args.notify is not None:
            cfg["notify"] = bool(args.notify)
        if not 0 < float(cfg["threshold_gb"]) < 2 ** 33:
            raise ValueError("Invalid automatic cleanup threshold")
        # RunAtLoad may run before bootstrap returns. Keep both triggers
        # paused until installation and state persistence have succeeded.
        cfg["enabled"] = False
        save_guard_config(cfg)
        sync_guard_mute_file(cfg, state)
        ok, msg = install_guard_launch_agent(cfg)
        if not ok:
            print(f"ERROR: {msg}", file=sys.stderr)
            return 1
        cfg["enabled"] = True
        state["circuit_open"] = False
        state["circuit_until_epoch"] = 0
        state["circuit_reason"] = ""
        state["cooldown_until_epoch"] = 0
        save_guard_state(state)
        sync_guard_mute_file(cfg, state)
        save_guard_config(cfg)
        print(f"OK: {msg}")
        print(f"Config saved to {GUARD_CONFIG_FILE} (threshold < {cfg['threshold_gb']} GB, recover >= {cfg['recover_gb']} GB)")
        return 0

    if act == "uninstall":
        cfg["enabled"] = False
        save_guard_config(cfg)
        sync_guard_mute_file(cfg, state)
        ok, msg = uninstall_guard_launch_agent()
        print(msg)
        return 0 if ok else 1

    if act in ("pause", "resume"):
        cfg["enabled"] = (act == "resume")
        if cfg["enabled"]:
            state["circuit_open"] = False
            state["circuit_until_epoch"] = 0
            state["circuit_reason"] = ""
            state["cooldown_until_epoch"] = 0
            save_guard_state(state)
            sync_guard_mute_file(cfg, state)
            save_guard_config(cfg)
        else:
            save_guard_config(cfg)
            sync_guard_mute_file(cfg, state)
        print(f"Auto-Guard {'RESUMED (enabled=True)' if cfg['enabled'] else 'PAUSED (enabled=False)'}.")
        return 0

    if act == "reset":
        state["circuit_open"] = False
        state["circuit_until_epoch"] = 0
        state["circuit_reason"] = ""
        state["cooldown_until_epoch"] = 0
        save_guard_state(state)
        sync_guard_mute_file(cfg, state)
        print("Auto-Guard cooldown and circuit breaker reset.")
        return 0

    if act == "history":
        if not GUARD_UI_APP.exists():
            print(f"Error: {GUARD_UI_APP} not installed.", file=sys.stderr)
            return 1
        run_cmd_capture(["/usr/bin/open", "-a", str(GUARD_UI_APP)], timeout=5)
        print(f"Opened {GUARD_UI_APP}")
        return 0

    if act == "test-banner":
        avail = fast_available_bytes("/")
        last_delta = int(state.get("last_delta_bytes", 0)) or 2269196288
        send_macos_notification(
            _t("内存守护 · 存储已自动优化", "Memory Guard · Storage Auto-Optimized"),
            _t("内存守护", "Memory Guard"),
            _t(
                f"已释放 {format_bytes(last_delta)} · 当前可用 {format_bytes(avail)}",
                f"Freed {format_bytes(last_delta)} · {format_bytes(avail)} available",
            ),
            is_alert=getattr(args, "alert", False),
        )
        print("Triggered native top-right Memory Guard banner.")
        return 0

    return 2


def build_parser() -> argparse.ArgumentParser:
    lang_choices = ["auto", "zh", "zh-Hans", "en"]
    sub_lang_parent = argparse.ArgumentParser(add_help=False)
    sub_lang_parent.add_argument("--lang", choices=lang_choices, default=argparse.SUPPRESS, help="Output language")

    p = argparse.ArgumentParser(
        prog="mac_cleaner.py",
        description="APFS-aware, white-box macOS junk scanner and safe cleaner.",
    )
    p.add_argument("--lang", choices=lang_choices, default=None, help="Output language (auto, zh, en)")
    sub = p.add_subparsers(dest="command", required=True)

    p_ov = sub.add_parser("overview", parents=[sub_lang_parent], help="Read-only macOS disk & key directory overview")
    p_ov.add_argument("--json", action="store_true", help="Output JSON")
    p_ov.set_defaults(func=cmd_overview)

    p_sc = sub.add_parser("scan", parents=[sub_lang_parent], help="Read-only categorized scan with risk tiers (L1/L2/L3)")
    p_sc.add_argument(
        "--categories",
        default="all",
        help="Comma-separated categories or 'all' (caches,logs,browsers,im,dev,ai,system,snapshots,orphans,large)",
    )
    p_sc.add_argument("--min-mb", type=int, default=20, help="Minimum item size in MB (default: 20)")
    p_sc.add_argument("--dry-run", action="store_true", help="Read-only scan without acquiring cleaner lock")
    p_sc.add_argument("--json", action="store_true", help="Output JSON")
    p_sc.set_defaults(func=cmd_scan)

    p_cl = sub.add_parser("clean", parents=[sub_lang_parent], help="Clean selected L1/L2 item IDs from last_scan.json")
    p_cl.add_argument("--ids", required=True, help="Comma-separated item IDs from scan")
    p_cl.add_argument("--mode", choices=["trash", "delete"], default="trash", help="File deletion mode (default: trash)")
    p_cl.add_argument("--include-running", action="store_true", help="Allow cleaning items whose app appears running")
    p_cl.add_argument("--allow-stale-manifest", action="store_true", help="Allow manifest older than 60 minutes")
    p_cl.add_argument("--dry-run", action="store_true", help="Preview without modifying disk")
    p_cl.add_argument("--confirm", action="store_true", help="Required flag to actually execute cleanup")
    p_cl.add_argument("--progress-stderr", action="store_true", help="Stream live __MG_PROG__ telemetry to stderr")
    p_cl.add_argument("--json", action="store_true", help="Output JSON")
    p_cl.set_defaults(func=cmd_clean)

    p_qc = sub.add_parser("quick-clean", parents=[sub_lang_parent], help="One-click habit cleanup (permanent delete L1 + safe L2, strict L3/L4/whitelist protection)")
    p_qc.add_argument("--min-mb", type=int, default=10, help="Minimum item size in MB (default: 10)")
    p_qc.add_argument("--dry-run", action="store_true", help="Preview what quick-clean would delete without touching disk")
    p_qc.add_argument("--json", action="store_true", help="Output JSON")
    p_qc.set_defaults(func=cmd_quick_clean)

    p_wl = sub.add_parser("whitelist", parents=[sub_lang_parent], help="Manage persistent exclusion whitelist")
    p_wl.add_argument("wl_action", choices=["list", "add", "remove"])
    p_wl.add_argument("pattern", nargs="?", default=None)
    p_wl.set_defaults(func=cmd_whitelist)

    p_gd = sub.add_parser("guard", parents=[sub_lang_parent], help="Low-disk (<6 GB) unattended background auto-cleaner & LaunchAgent manager")
    gd_sub = p_gd.add_subparsers(dest="guard_action", required=True)

    p_g_st = gd_sub.add_parser("status", parents=[sub_lang_parent], help="Show auto-guard LaunchAgent, threshold, and circuit-breaker state")
    p_g_st.add_argument("--json", action="store_true")

    p_g_ck = gd_sub.add_parser("check", parents=[sub_lang_parent], help="Run one watermark check (triggers safe auto-clean if free < threshold)")
    p_g_ck.add_argument("--force", action="store_true", help="Force trigger regardless of free space / cooldown")
    p_g_ck.add_argument("--dry-run", action="store_true", help="Preview unattended cleanup without deleting")
    p_g_ck.add_argument("--quiet", action="store_true", help="Suppress macOS desktop notification")
    p_g_ck.add_argument("--verbose", action="store_true", help="Print status even when non-TTY and healthy")
    p_g_ck.add_argument("--threshold-gb", type=float, default=None, help="Temporary threshold override in GB")
    p_g_ck.add_argument("--json", action="store_true")

    p_g_in = gd_sub.add_parser("install", parents=[sub_lang_parent], help="Configure and enable background LaunchAgent")
    p_g_in.add_argument("--threshold-gb", type=float, default=None, help="Trigger threshold in GB (default: 6.0)")
    p_g_in.add_argument("--recover-gb", type=float, default=None, help="Hysteresis reset watermark in GB (default: 6.5)")
    p_g_in.add_argument("--interval-sec", type=int, default=None, help="Check interval in seconds (default: 300)")
    p_g_in.add_argument("--cooldown-sec", type=int, default=None, help="Post-clean cooldown in seconds (default: 1800)")
    p_g_in.add_argument("--include-containers", dest="include_containers", action="store_true", default=None)
    p_g_in.add_argument("--no-containers", dest="include_containers", action="store_false")
    p_g_in.add_argument("--notify", dest="notify", action="store_true", default=None)
    p_g_in.add_argument("--no-notify", dest="notify", action="store_false")

    gd_sub.add_parser("uninstall", parents=[sub_lang_parent], help="Unload and remove background LaunchAgent")
    gd_sub.add_parser("pause", parents=[sub_lang_parent], help="Temporarily pause auto-guard triggers")
    gd_sub.add_parser("resume", parents=[sub_lang_parent], help="Resume auto-guard triggers")
    gd_sub.add_parser("reset", parents=[sub_lang_parent], help="Reset active cooldown and circuit breaker")
    gd_sub.add_parser("history", parents=[sub_lang_parent], help="Open native macOS Cleanup History window (/Applications/内存守护.app)")
    p_g_tb = gd_sub.add_parser("test-banner", parents=[sub_lang_parent], help="Trigger a live preview of the top-right native macOS banner")
    p_g_tb.add_argument("--alert", action="store_true", help="Preview low-disk alert style")
    p_gd.set_defaults(func=cmd_guard)

    return p


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    set_cli_language(getattr(args, "lang", None))
    if args.func == cmd_guard:
        try:
            return int(args.func(args))
        except (OSError, ValueError, TypeError, OverflowError) as exc:
            print(f"Guard command failed: {exc}", file=sys.stderr)
            return 1
    return int(args.func(args))


if __name__ == "__main__":
    raise SystemExit(main())
