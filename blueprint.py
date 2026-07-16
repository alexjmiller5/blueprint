#!/usr/bin/env python3
# /// script
# requires-python = ">=3.10"
# dependencies = ["pyyaml>=6.0"]
# ///
import os
import sys
import yaml
import shutil
import argparse
import subprocess
import plistlib
import tempfile
from datetime import datetime

SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
REPO_ROOT = SCRIPT_DIR
SETTINGS_PATH = os.path.join(SCRIPT_DIR, "settings.yaml")
AGENTS_DIR = os.path.expanduser("~/Library/LaunchAgents")
SSH_KEY_PATH = os.path.expanduser("~/.ssh/blueprint_deploy_key")
DEFAULT_LABEL_PREFIX = "local.blueprint"  # reverse-DNS prefix for LaunchAgent labels


def run_cmd(cmd, cwd=None, ignore_error=False, capture_output=False):
    try:
        result = subprocess.run(
            cmd,
            cwd=cwd,
            check=not ignore_error,
            stdout=subprocess.PIPE if capture_output else None,
            stderr=subprocess.PIPE if capture_output else None,
            text=True,
        )
        return result.stdout.strip() if capture_output and result.stdout else None
    except subprocess.CalledProcessError as e:
        if not ignore_error:
            print(f"❌ Command failed: {' '.join(cmd)}")
            if e.stderr:
                print(f"   Error: {e.stderr.strip()}")
        return None


def git_push(modules=None):
    print("🐙 Preparing Git commit...")
    if modules:
        paths_to_add = []
        for mod in modules:
            mod_path = os.path.join("modules", mod)
            if os.path.exists(os.path.join(REPO_ROOT, mod_path)):
                paths_to_add.append(mod_path)

        if not paths_to_add:
            print("   ⚠️ No valid module paths found to add.")
            return

        print(f"   Targeting modules: {', '.join(modules)}")
        run_cmd(["git", "add"] + paths_to_add, cwd=REPO_ROOT)
        timestamp = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        commit_msg = f"Auto-backup: {', '.join(modules)} - {timestamp}"
    else:
        print("   Staging all changes...")
        run_cmd(["git", "add", "."], cwd=REPO_ROOT)
        timestamp = datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        commit_msg = f"Auto-backup: {timestamp}"

    res = subprocess.run(
        ["git", "diff", "--cached", "--quiet"], cwd=REPO_ROOT, check=False
    )

    if res.returncode == 0:
        print("   No changes detected to commit.")
        return

    print("   Changes detected. Committing...")
    run_cmd(
        [
            "git",
            "-c",
            "user.name=Blueprint Bot",
            "-c",
            "user.email=bot@blueprint.local",
            "-c",
            "commit.gpgsign=false",
            "commit",
            "-m",
            commit_msg,
        ],
        cwd=REPO_ROOT,
    )

    ssh_cmd = f"ssh -i {SSH_KEY_PATH} -o IdentitiesOnly=yes"
    print("   Pushing to origin...")
    run_cmd(
        ["git", "-c", f"core.sshCommand={ssh_cmd}", "push", "origin", "main"],
        cwd=REPO_ROOT,
    )
    print("✅ Git push successful.")


def get_bundle_id(app_name):
    cmd = ["osascript", "-e", f'id of app "{app_name}"']
    return run_cmd(cmd, capture_output=True, ignore_error=True)


def sync_path(src, dest, is_directory):
    src = os.path.expanduser(src)
    dest = os.path.expanduser(dest)

    if not os.path.exists(src):
        print(f"   ⚠️ Source not found: {src}")
        return

    os.makedirs(os.path.dirname(dest), exist_ok=True)

    if is_directory:
        src_clean = src.rstrip("/") + "/"
        cmd = ["rsync", "-av", "--delete", src_clean, dest]
        res = subprocess.run(
            cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True
        )
        if res.returncode == 0:
            print(f"   📂 Synced Dir: {src} -> {dest}")
        else:
            print(f"   ❌ rsync failed: {res.stderr}")
    else:
        try:
            shutil.copy2(src, dest)
            print(f"   📄 Synced File: {src} -> {dest}")
        except Exception as e:
            print(f"   ❌ Copy failed: {e}")


def handle_plist(app_name, repo_path, direction):
    bundle_id = get_bundle_id(app_name)
    if not bundle_id:
        print(f"   ⚠️ Could not resolve Bundle ID for '{app_name}'")
        return

    plist_filename = f"{bundle_id}.plist"
    repo_file = os.path.join(repo_path, plist_filename)

    if direction == "dump":
        with tempfile.NamedTemporaryFile(delete=False) as tmp:
            temp_path = tmp.name

        run_cmd(["defaults", "export", bundle_id, temp_path], ignore_error=True)

        if os.path.getsize(temp_path) > 0:
            try:
                with open(temp_path, "rb") as f:
                    data = plistlib.load(f)
                with open(repo_file, "wb") as f:
                    plistlib.dump(data, f)
                print(f"   ⚙️  Dumped Plist: {app_name} -> {repo_file}")
            except Exception as e:
                print(f"   ❌ Plist parsing failed for {app_name}: {e}")
            finally:
                os.remove(temp_path)
        else:
            print(f"   ⚠️ Defaults export empty for {bundle_id}")
            os.remove(temp_path)

    elif direction == "restore":
        if not os.path.exists(repo_file):
            print(f"   ⚠️ Backup not found: {repo_file}")
            return

        print(f"   ♻️  Restoring {app_name}...")
        if app_name not in ["Finder", "Dock"]:
            run_cmd(["killall", app_name], ignore_error=True)

        run_cmd(["defaults", "import", bundle_id, repo_file])
        run_cmd(["killall", "cfprefsd"], ignore_error=True)

        if app_name == "Dock":
            run_cmd(["killall", "Dock"])
        elif app_name == "Finder":
            run_cmd(["killall", "Finder"])
        else:
            run_cmd(["open", "-a", app_name], ignore_error=True)


def process_modules(modules, config, mode):
    print(f"\n🚀 Starting {mode.upper()} process...\n")

    defaults = config.get("defaults", {})
    backup_dir_name = defaults.get("backup_dir", "backup")
    global_profile = defaults.get("active_profile", "personal")

    for module_name in modules:
        mod_conf = config["modules"].get(module_name)
        if not mod_conf:
            continue
        if not mod_conf.get("enabled", True):
            continue

        # 1. Determine active profile (Module specific > Global default)
        active_profile = mod_conf.get("active_profile", global_profile)

        print(f"[{module_name}] (Profile: {active_profile})")

        module_root = os.path.join(REPO_ROOT, "modules", module_name)
        module_backup_dir = os.path.join(module_root, backup_dir_name)

        # --- Files/Dirs ---
        if "copy" in mod_conf:
            for item in mod_conf["copy"]:
                sys_path = os.path.expanduser(item["src"])
                dest_filename = os.path.basename(item.get("dest", sys_path))
                is_dir = (
                    os.path.isdir(sys_path)
                    if os.path.exists(sys_path)
                    else (not os.path.splitext(sys_path)[1])
                )
                is_profile_item = item.get("profile", False)

                repo_backup_path = os.path.join(module_backup_dir, dest_filename)

                if mode == "dump":
                    # Always sync to generic backup folder
                    os.makedirs(module_backup_dir, exist_ok=True)
                    sync_path(sys_path, repo_backup_path, is_dir)

                    # If profile item, ALSO sync to specific profile folder
                    if is_profile_item:
                        module_profile_dir = os.path.join(
                            module_root, "profiles", active_profile
                        )
                        repo_profile_path = os.path.join(
                            module_profile_dir, dest_filename
                        )

                        os.makedirs(module_profile_dir, exist_ok=True)
                        sync_path(sys_path, repo_profile_path, is_dir)

                elif mode == "restore":
                    # If profile item, restore from PROFILE folder
                    if is_profile_item:
                        module_profile_dir = os.path.join(
                            module_root, "profiles", active_profile
                        )
                        repo_profile_path = os.path.join(
                            module_profile_dir, dest_filename
                        )
                        sync_path(repo_profile_path, sys_path, is_dir)
                    # Else restore from BACKUP
                    else:
                        sync_path(repo_backup_path, sys_path, is_dir)

        # --- Plists ---
        if "app_name" in mod_conf:
            if mode == "dump":
                os.makedirs(module_backup_dir, exist_ok=True)
            handle_plist(mod_conf["app_name"], module_backup_dir, mode)

        # --- Custom Scripts ---
        script_key = "restore_script" if mode == "restore" else "script"
        if script_key in mod_conf:
            script_name = mod_conf[script_key]
            script_path = os.path.join(module_root, script_name)
            if not os.path.exists(script_path):
                script_path = os.path.join(REPO_ROOT, "scripts", script_name)

            if os.path.exists(script_path):
                print(f"   🏃 Running {script_key}: {script_name}")
                interpreter = (
                    "/usr/bin/python3" if script_name.endswith(".py") else "/bin/bash"
                )
                subprocess.run([interpreter, script_path], cwd=REPO_ROOT, check=False)


def unload_all_agents(label_prefix=DEFAULT_LABEL_PREFIX):
    print("\n🛑 Unloading all Blueprint agents...")
    prefix = label_prefix + "."
    if not os.path.exists(AGENTS_DIR):
        return
    agents = [
        f
        for f in os.listdir(AGENTS_DIR)
        if f.startswith(prefix) and f.endswith(".plist")
    ]
    for agent in agents:
        plist_path = os.path.join(AGENTS_DIR, agent)
        run_cmd(["launchctl", "unload", plist_path], ignore_error=True)
        try:
            os.remove(plist_path)
            print(f"   [-] Unloaded and deleted: {agent}")
        except OSError:
            pass


def generate_agents(modules, config, defaults):
    print("\n⚙️  Configuring Launch Agents...")

    label_prefix = defaults.get("label_prefix", DEFAULT_LABEL_PREFIX)

    # 1. Locate 'uv' executable
    uv_path = shutil.which("uv")
    if not uv_path:
        # Fallback check for common install locations
        for p in [
            os.path.expanduser("~/.cargo/bin/uv"),
            "/opt/homebrew/bin/uv",
            "/usr/local/bin/uv",
        ]:
            if os.path.exists(p):
                uv_path = p
                break

    if not uv_path:
        print("❌ Error: 'uv' executable not found. Agents cannot be generated.")
        return

    # 2. Capture current PATH for child processes
    current_path = os.environ.get("PATH", "/usr/bin:/bin:/usr/sbin:/sbin")

    for module_name in modules:
        mod_conf = config["modules"].get(module_name)
        if not mod_conf or not mod_conf.get("enabled", True):
            continue

        watch_paths = []
        if "watch" in mod_conf:
            for p in mod_conf["watch"]:
                watch_paths.append(os.path.expanduser(p))
        if "app_name" in mod_conf:
            bid = get_bundle_id(mod_conf["app_name"])
            if bid:
                watch_paths.append(
                    os.path.expanduser(f"~/Library/Preferences/{bid}.plist")
                )

        if not watch_paths and "interval" not in mod_conf:
            continue

        label = f"{label_prefix}.{module_name}"
        plist_path = os.path.join(AGENTS_DIR, f"{label}.plist")

        plist_content = {
            "Label": label,
            "WorkingDirectory": REPO_ROOT,  # Required for uv to find pyproject.toml/.venv
            "ProgramArguments": [
                uv_path,
                "run",
                os.path.abspath(__file__),
                "--dump",
                module_name,
            ],
            "StandardOutPath": f"/tmp/{label}.out.log",
            "StandardErrorPath": f"/tmp/{label}.err.log",
            "EnvironmentVariables": {"PATH": current_path},
        }

        if watch_paths:
            plist_content["WatchPaths"] = watch_paths
            plist_content["ThrottleInterval"] = mod_conf.get(
                "throttle", defaults.get("throttle", 30)
            )
        elif "interval" in mod_conf:
            plist_content["StartInterval"] = mod_conf["interval"]

        if os.path.exists(plist_path):
            run_cmd(["launchctl", "unload", plist_path], ignore_error=True)

        with open(plist_path, "wb") as f:
            plistlib.dump(plist_content, f)

        run_cmd(["launchctl", "load", plist_path], ignore_error=True)
        print(f"   [+] Loaded Agent: {module_name}")


def set_active_profile(module_name, profile_name, config):
    print(f"\n🔄 Switching module '{module_name}' to profile '{profile_name}'...")

    if module_name not in config["modules"]:
        print(f"   ❌ Module '{module_name}' not found in settings.")
        return

    # 1. Unload the specific agent to stop watching
    label_prefix = config.get("defaults", {}).get("label_prefix", DEFAULT_LABEL_PREFIX)
    label = f"{label_prefix}.{module_name}"
    plist_path = os.path.join(AGENTS_DIR, f"{label}.plist")
    if os.path.exists(plist_path):
        print("   🛑 Unloading agent to prevent overwrite...")
        run_cmd(["launchctl", "unload", plist_path], ignore_error=True)

    # 2. Update config object and save to file
    config["modules"][module_name]["active_profile"] = profile_name
    print("   💾 Updating settings.yaml...")
    with open(SETTINGS_PATH, "w") as f:
        # Note: This will strip comments from the YAML file
        yaml.safe_dump(config, f, sort_keys=False)

    # 3. Restore files for the new profile
    process_modules([module_name], config, "restore")

    # 4. Reload the agent
    generate_agents([module_name], config, config.get("defaults", {}))
    print(f"\n✅ Successfully switched {module_name} to {profile_name}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("modules", nargs="*", help="Specific modules")
    parser.add_argument("--all", action="store_true", help="All modules")
    parser.add_argument("--dump", action="store_true", help="System -> Repo")
    parser.add_argument("--restore", action="store_true", help="Repo -> System")
    parser.add_argument("--load-agents", action="store_true", help="Update Agents")
    parser.add_argument("--unload-agents", action="store_true", help="Remove Agents")
    parser.add_argument("--no-git", action="store_true", help="Skip Git push")
    parser.add_argument(
        "--set-profile",
        nargs=2,
        metavar=("MODULE", "PROFILE"),
        help="Switch profile for a module",
    )

    args = parser.parse_args()

    full_config = {}
    if os.path.exists(SETTINGS_PATH):
        with open(SETTINGS_PATH, "r") as f:
            full_config = yaml.safe_load(f) or {}

    if args.unload_agents:
        prefix = full_config.get("defaults", {}).get(
            "label_prefix", DEFAULT_LABEL_PREFIX
        )
        unload_all_agents(prefix)
        sys.exit(0)

    if not full_config:
        print(f"❌ Settings not found: {SETTINGS_PATH}")
        sys.exit(1)

    if args.set_profile:
        set_active_profile(args.set_profile[0], args.set_profile[1], full_config)
        sys.exit(0)

    all_modules = list(full_config.get("modules", {}).keys())
    target_modules = all_modules if args.all else args.modules
    defaults = full_config.get("defaults", {})

    if args.load_agents and not target_modules:
        target_modules = all_modules

    if not target_modules and not args.load_agents:
        parser.print_help()
        sys.exit(0)

    if args.dump:
        process_modules(target_modules, full_config, "dump")
        if not args.no_git and defaults.get("git_push", True):
            modules_to_commit = target_modules if not args.all else None
            git_push(modules=modules_to_commit)

    if args.restore:
        process_modules(target_modules, full_config, "restore")

    if args.load_agents:
        generate_agents(target_modules, full_config, defaults)
