// Lantern's updater for Zigbee2MQTT. The Lantern app adds this extension when
// "Update Zigbee2MQTT" is tapped, and removes it once the result has been seen.
//
// 1. While Zigbee2MQTT keeps running, the new version is downloaded, installed
//    and built in a folder of its own, and loaded once as a test.
// 2. index.js is replaced by a stand-in and Zigbee2MQTT stops. Whatever keeps
//    it running (service, task, script) starts the stand-in, which can change
//    files that are locked while Zigbee2MQTT runs (Windows).
// 3. The stand-in starts the new version and waits until this extension reports
//    from inside it. If it does not, the old version is put back.
//
// It only ever installs releases of github.com/Koenkk/zigbee2mqtt.
"use strict";
const fs = require("node:fs");
const path = require("node:path");
const {execFileSync, spawn} = require("node:child_process");

const source = fs.readFileSync(__filename, "utf8");
const TOPIC = "bridge/lantern_update";
const WIN = process.platform === "win32";
const MARK = "// lantern-update stand-in";
const wait = (ms) => new Promise((r) => setTimeout(r, ms));
const minutes = (name, normal) => Number(process.env[name] || normal) * 60000;
const readJson = (file) => {
    try {
        return JSON.parse(fs.readFileSync(file, "utf8"));
    } catch {
        return undefined;
    }
};
const writeJson = (file, value) => {
    fs.writeFileSync(`${file}.new`, JSON.stringify(value));
    fs.renameSync(`${file}.new`, file);
};
const versionOf = (dir) => readJson(path.join(dir, "package.json"))?.version;

/**
 * Whether somebody started Zigbee2MQTT by typing in a window, so nothing would
 * start it again. On Windows a scheduled task has a (hidden) console as well;
 * what tells it apart is session 0, where nobody can be signed in.
 */
function startedByHand() {
    if (!process.stdout.isTTY) return false;
    if (!WIN) return true;
    try {
        const tasklist = path.join(process.env.SystemRoot || "C:\\Windows", "System32", "tasklist.exe");
        const row = execFileSync(tasklist, ["/fi", `PID eq ${process.pid}`, "/fo", "csv", "/nh"], {encoding: "utf8", windowsHide: true, timeout: 15000});
        return !/^"[^"]*","\d+","[^"]*","0",/m.test(row);
    } catch {
        return true;
    }
}

class Places {
    constructor(root, data) {
        this.root = root;
        this.data = data;
        this.dir = path.join(data, "lantern_update");
        this.state = path.join(this.dir, "state.json");
        this.job = path.join(this.dir, "job.json");
        this.log = path.join(this.dir, "update.log");
        this.stage = path.join(root, ".lantern-update");
    }

    note(text) {
        fs.mkdirSync(this.dir, {recursive: true});
        fs.appendFileSync(this.log, `${new Date().toISOString()} ${text}\n`);
    }

    /** Runs a program and returns what it printed. Arguments never hold user input. */
    run(cwd, program, args, {env = {}, limit = 20} = {}) {
        this.note(`> ${program} ${args.join(" ")}   (${cwd})`);
        return new Promise((resolve, reject) => {
            const child = spawn(program, args, {
                cwd,
                // pnpm is a script on Windows, which only a shell can start.
                shell: WIN && program === "pnpm",
                windowsHide: true,
                stdio: ["ignore", "pipe", "pipe"],
                // CI: never wait for an answer on a keyboard nobody uses.
                env: {...process.env, CI: "true", COREPACK_ENABLE_DOWNLOAD_PROMPT: "0", GIT_TERMINAL_PROMPT: "0", ...env},
            });
            let out = "";
            let all = "";
            child.stdout.on("data", (d) => {
                out += d;
                all += d;
            });
            child.stderr.on("data", (d) => {
                all += d;
            });
            const timer = setTimeout(() => {
                all += `\nstopped after ${limit} minutes`;
                child.kill();
            }, limit * 60000);
            child.on("error", (e) => {
                clearTimeout(timer);
                reject(new Error(e.code === "ENOENT" ? `The program ${program} was not found on the computer.` : e.message));
            });
            child.on("close", (code) => {
                clearTimeout(timer);
                if (all.trim()) this.note(all.trim().slice(-4000));
                if (code === 0) resolve(out.trim());
                else reject(new Error(`${program} ${args[0]} failed: ${all.trim().split("\n").slice(-3).join(" ").slice(-300)}`));
            });
        });
    }

    git(...args) {
        return this.run(this.root, "git", args);
    }

    async removeStage() {
        if (!fs.existsSync(this.stage)) return;
        try {
            fs.rmSync(this.stage, {recursive: true, force: true, maxRetries: 5, retryDelay: 500});
            await this.git("worktree", "prune");
        } catch (e) {
            this.note(`could not remove ${this.stage}: ${e.message}`);
        }
    }
}

class LanternUpdate {
    constructor(_zigbee, mqtt, state, _publishEntityState, eventBus, _enableDisable, _restart, _add, settings, logger) {
        this.zigbee = _zigbee;
        this.mqtt = mqtt;
        this.states = state;
        this.eventBus = eventBus;
        this.logger = logger;
        this.base = settings.get().mqtt.base_topic;
        const root = path.dirname(require.main?.filename ?? process.argv[1]);
        this.at = new Places(root, process.env.ZIGBEE2MQTT_DATA || path.join(root, "data"));
        this.busy = false;
    }

    async start() {
        this.eventBus.onMQTTMessage(this, (m) => this.heard(m));
        const now = versionOf(this.at.root);
        const old = readJson(this.at.state);
        this.current = old ?? {phase: "idle"};
        if (old?.phase === "switching") {
            // Being asked to start means the stick and the broker work.
            this.current = now === old.to ? {phase: "done", from: old.from, to: old.to} : {...old, phase: "failed", error: "The update was interrupted."};
            writeJson(this.at.state, this.current);
            this.at.note(`${now} runs: ${this.current.phase}`);
        } else if (old?.phase === "preparing") {
            this.current = {...old, phase: "failed", error: "Zigbee2MQTT stopped while the update was being prepared. Nothing was changed."};
            writeJson(this.at.state, this.current);
        }
        if (this.current.phase === "done" || this.current.phase === "failed") void this.at.removeStage();
        this.blocked = this.obstacle();
        await this.publish();
    }

    async stop() {
        this.eventBus.removeListeners(this);
    }

    async publish(change) {
        if (change) {
            this.current = {...this.current, ...change};
            fs.mkdirSync(this.at.dir, {recursive: true});
            writeJson(this.at.state, this.current);
        }
        await this.mqtt.publish(TOPIC, JSON.stringify({...this.current, version: versionOf(this.at.root), blocked: this.blocked ?? null}), {
            clientOptions: {retain: true},
            skipLog: true,
        });
    }

    /** Why this installation cannot be updated from here, as a code the app explains. */
    obstacle() {
        const env = process.env;
        if (env.SUPERVISOR_TOKEN || env.HASSIO_TOKEN) return "home_assistant";
        if (fs.existsSync("/.dockerenv") || fs.existsSync("/run/.containerenv") || env.KUBERNETES_SERVICE_HOST) return "container";
        if (readJson(path.join(this.at.root, "package.json"))?.name !== "zigbee2mqtt" || !fs.existsSync(path.join(this.at.root, ".git"))) return "no_git";
        if (startedByHand() || env.NOTIFY_SOCKET) return "no_restart";
    }

    /** A device whose firmware is being written: stopping now would spoil it. */
    updatingDevice() {
        for (const d of this.zigbee.devicesIterator()) if (this.states.get(d)?.update?.state === "updating") return d.name;
    }

    async heard({topic, message}) {
        const start = `${this.base}/bridge/request/lantern_update/start`;
        const clear = `${this.base}/bridge/request/lantern_update/clear`;
        if (topic === clear && !this.busy) {
            fs.rmSync(this.at.state, {force: true});
            this.current = {phase: "idle"};
            // Empty and retained: forget the topic altogether.
            await this.mqtt.publish(TOPIC, "", {clientOptions: {retain: true}, skipLog: true});
        }
        if (topic !== start || this.busy) return;
        this.busy = true;
        let to;
        try {
            to = `${JSON.parse(message).version}`;
            await this.prepare(to);
        } catch (e) {
            this.busy = false;
            this.logger.error(`Lantern update: ${e.message}`);
            this.at.note(`failed: ${e.stack}`);
            await this.at.removeStage();
            await this.publish({phase: "failed", error: `${e.message} Nothing was changed.`});
        }
    }

    async prepare(to) {
        const {at} = this;
        const from = versionOf(at.root);
        const [a, b] = [from, to].map((v) => (/^\d+\.\d+\.\d+$/.test(v) ? v.split(".").map(Number) : undefined));
        if (!a || !b) throw new Error("Only released versions can be updated.");
        if (a[0] !== b[0]) throw new Error(`Version ${b[0]} is a big change that needs a look at its instructions first.`);
        if (b[1] < a[1] || (b[1] === a[1] && b[2] <= a[2])) throw new Error(`Version ${from} is not older than ${to}.`);
        this.blocked = this.obstacle();
        if (this.blocked) throw new Error("This installation cannot be updated from here.");
        this.refuseWhileUpdating();
        fs.rmSync(at.log, {force: true});
        this.current = {};
        await this.publish({phase: "preparing", step: "download", from, to});

        const free = fs.statfsSync(at.root);
        if (free.bavail * free.bsize < 1.5e9) throw new Error("The computer has less than 1.5 GB free.");
        const remote = await at.git("remote", "get-url", "origin");
        if (!/^(https:\/\/|git@|ssh:\/\/git@)github\.com[/:]Koenkk\/zigbee2mqtt(\.git)?\/?$/i.test(remote)) throw new Error("This Zigbee2MQTT was not installed from its official source.");
        const edited = await at.git("status", "--porcelain", "--untracked-files=no");
        if (edited) throw new Error(`Files of Zigbee2MQTT were changed by hand: ${edited.split("\n").map((l) => l.trim().split(/\s+/).pop()).slice(0, 3).join(", ")}.`);
        const head = await at.git("rev-parse", "HEAD");
        const release = await at.git("ls-remote", "origin", `refs/tags/${from}`, `refs/tags/${from}^{}`);
        if (!release.includes(head)) throw new Error(`This is not the released version ${from}, but a changed or development one.`);
        const shallow = (await at.git("rev-parse", "--is-shallow-repository")) === "true";
        await at.git("fetch", ...(shallow ? ["--depth", "1"] : []), "--force", "origin", `refs/tags/${to}:refs/tags/${to}`);
        const commit = await at.git("rev-parse", `refs/tags/${to}^{commit}`);

        await this.publish({step: "install"});
        await at.removeStage();
        await at.git("worktree", "prune");
        await at.git("worktree", "add", "--detach", "--force", at.stage, commit);
        if (versionOf(at.stage) !== to) throw new Error("The download does not hold the expected version.");
        const {satisfies} = require(path.join(at.root, "node_modules", "semver"));
        const needs = readJson(path.join(at.stage, "package.json")).engines.node;
        if (!satisfies(process.version, needs)) throw new Error(`Version ${to} needs Node.js ${needs}; the computer has ${process.version}.`);
        await at.run(at.stage, "pnpm", ["install", "--frozen-lockfile"], {limit: 40});

        await this.publish({step: "build"});
        await at.run(at.stage, "pnpm", ["run", "build"], {limit: 40});
        const trial = path.join(at.stage, "trial-data");
        fs.mkdirSync(trial, {recursive: true});
        await at.run(at.stage, process.execPath, ["-e", "import('./dist/controller.js').then(() => process.exit(0), (e) => { console.error(e); process.exit(1); })"], {env: {ZIGBEE2MQTT_DATA: trial}, limit: 5});

        this.refuseWhileUpdating();
        const backup = path.join(at.dir, `backup-${from}`);
        fs.rmSync(backup, {recursive: true, force: true});
        fs.mkdirSync(backup, {recursive: true});
        for (const f of fs.readdirSync(at.data)) if (/\.(ya?ml|db|json)$/.test(f)) fs.copyFileSync(path.join(at.data, f), path.join(backup, f));
        const runner = path.join(at.dir, "runner.cjs");
        fs.writeFileSync(runner, source);
        writeJson(at.job, {root: at.root, data: at.data, from, to, head, commit, backup, tries: 0});
        await this.publish({phase: "switching", step: undefined});
        fs.writeFileSync(path.join(at.root, "index.js"), `${MARK}: finishes the update to ${to}\nrequire(${JSON.stringify(runner)}).run(${JSON.stringify(at.job)});\n`);
        await wait(1000);
        // What a service manager sends: Zigbee2MQTT saves everything and ends.
        setTimeout(() => process.exit(0), 45000).unref();
        process.emit("SIGTERM", "SIGTERM");
    }

    refuseWhileUpdating() {
        const name = this.updatingDevice();
        if (name) throw new Error(`${name} is being updated. Wait until that is done.`);
    }
}

// ---- The stand-in: runs in place of Zigbee2MQTT ----

async function install(at) {
    try {
        await at.run(at.root, "pnpm", ["install", "--frozen-lockfile", "--offline"]);
    } catch (e) {
        at.note(`offline: ${e.message}`);
        await at.run(at.root, "pnpm", ["install", "--frozen-lockfile"]);
    }
}

async function putBack(at, job, why) {
    at.note(`putting ${job.from} back: ${why}`);
    // index.js stays the stand-in until everything else is in place.
    await at.git("checkout", job.head, "--", ".", ":!index.js");
    await install(at);
    const kept = path.join(at.dir, "dist-old");
    if (fs.existsSync(kept)) {
        fs.rmSync(path.join(at.root, "dist"), {recursive: true, force: true, maxRetries: 5, retryDelay: 500});
        fs.renameSync(kept, path.join(at.root, "dist"));
    }
    const config = path.join(job.backup, "configuration.yaml");
    if (!fs.readFileSync(config).equals(fs.readFileSync(path.join(job.data, "configuration.yaml")))) fs.copyFileSync(config, path.join(job.data, "configuration.yaml"));
    await at.git("reset", "--hard", job.head);
    writeJson(at.state, {phase: "failed", from: job.from, to: job.to, restored: true, error: `${why} Version ${job.from} was put back.`});
    fs.rmSync(at.job, {force: true});
}

async function switchOver(at, job) {
    await at.git("checkout", job.commit, "--", ".", ":!index.js");
    await install(at);
    const dist = path.join(at.root, "dist");
    const kept = path.join(at.dir, "dist-old");
    if (!fs.existsSync(kept)) fs.renameSync(dist, kept);
    fs.rmSync(dist, {recursive: true, force: true});
    fs.cpSync(path.join(at.stage, "dist"), dist, {recursive: true});
    // Last: this also brings back the real index.js and drops removed files.
    await at.git("reset", "--hard", job.commit);
}

async function run(jobFile) {
    const job = readJson(jobFile);
    if (!job) {
        console.error("Lantern update: nothing to do, but index.js is still the stand-in. Run: git checkout index.js");
        process.exit(1);
    }
    const at = new Places(job.root, job.data);
    let child;
    let quitting = false;
    for (const s of ["SIGINT", "SIGTERM"]) {
        process.on(s, () => {
            quitting = true;
            child?.kill(s);
        });
    }
    try {
        job.tries += 1;
        writeJson(jobFile, job);
        at.note(`stand-in started, try ${job.tries}`);
        if (job.tries > 1) throw new Error("The update was interrupted.");
        await switchOver(at, job);
        const deadline = Date.now() + minutes("LANTERN_UPDATE_WAIT", 6);
        for (let starts = 1; ; starts++) {
            at.note(`starting ${job.to}, start ${starts}`);
            let ended;
            child = spawn(process.execPath, [...process.execArgv, ...process.argv.slice(1)], {cwd: process.cwd(), stdio: "inherit", windowsHide: true});
            child.on("exit", (code) => {
                ended = code ?? 1;
            });
            child.on("error", () => {
                ended = 1;
            });
            while (ended === undefined && Date.now() < deadline && readJson(at.state)?.phase !== "done") await wait(1000);
            if (readJson(at.state)?.phase === "done") {
                fs.rmSync(jobFile, {force: true});
                fs.rmSync(path.join(at.dir, "dist-old"), {recursive: true, force: true});
                at.note("done");
                // Stay until it ends, so whoever keeps it running sees one program.
                while (ended === undefined) await wait(1000);
                process.exit(ended);
            }
            if (quitting) process.exit(ended ?? 0); // The computer shuts down: the next start puts the old version back.
            if (ended === undefined) {
                const gone = new Promise((r) => child.on("exit", r));
                child.kill();
                await Promise.race([gone, wait(20000)]);
                throw new Error(`Version ${job.to} did not start in time.`);
            }
            if (starts === 3 || Date.now() >= deadline) throw new Error(`Version ${job.to} stopped right after starting.`);
            await wait(10000);
        }
    } catch (e) {
        try {
            if (quitting) process.exit(1);
            // The real index.js may be back already; hold the place again.
            fs.writeFileSync(path.join(at.root, "index.js"), `${MARK}\nrequire(${JSON.stringify(__filename)}).run(${JSON.stringify(jobFile)});\n`);
            await putBack(at, job, e.message);
        } catch (e2) {
            at.note(`could not put it back: ${e2.stack}`);
            process.exit(1); // Started again, it tries again.
        }
    }
    process.exit(1); // Whoever keeps Zigbee2MQTT running starts the old version.
}

module.exports = LanternUpdate;
module.exports.run = run;
