// CodeBuild Lambda's sandbox lets bash/node exec ssh, but not the Dagger CLI (Go fork/exec -> EPERM).
// Relay: listen on a unix socket; for each connection spawn `ssh <host>` (the remote forced
// command is `buildctl dial-stdio`) and pipe bytes both ways. Then DAGGER_ENGINE=unix://<socket>.
// Usage: node ssh-relay.js /tmp/dagger.sock dagger@1.2.3.4 [extra ssh args...]
const net = require("net");
const fs = require("fs");
const { spawn } = require("child_process");

const [sock, host, ...sshArgs] = process.argv.slice(2);
try { fs.unlinkSync(sock); } catch {}

net.createServer((conn) => {
  const ssh = spawn("ssh", ["-o", "BatchMode=yes", "-T", ...sshArgs, host], { stdio: ["pipe", "pipe", "inherit"] });
  conn.pipe(ssh.stdin);
  ssh.stdout.pipe(conn);
  conn.on("close", () => ssh.kill());
  ssh.on("exit", () => conn.destroy());
  conn.on("error", () => ssh.kill());
}).listen(sock, () => console.log(`relay ${sock} -> ${host}`));
