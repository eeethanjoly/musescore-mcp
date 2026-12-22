import { spawn } from 'node:child_process';
export interface CommandInput { executable: string; args: string[]; cwd: string; signal: AbortSignal; timeoutMs: number }
export interface CommandResult { code: number; output: string; outputTruncated?: boolean }
export function runMuseScore(input: CommandInput): Promise<CommandResult> {
  return new Promise((resolve, reject) => {
    input.signal.throwIfAborted();
    const child = spawn(input.executable, input.args, { cwd: input.cwd, shell: false, windowsHide: true, stdio: ['ignore', 'pipe', 'pipe'] });
    let output = '', terminal = false, timedOut = false, outputTruncated = false;
    const append = (value: Buffer) => { const text = value.toString('utf8'), remaining = 128000 - output.length; if (text.length > remaining) outputTruncated = true; if (remaining > 0) output += text.slice(0, remaining); };
    child.stdout?.on('data', append); child.stderr?.on('data', append);
    const abort = () => { child.kill(); };
    const timer = setTimeout(() => { timedOut = true; child.kill(); }, input.timeoutMs);
    const cleanup = () => { clearTimeout(timer); input.signal.removeEventListener('abort', abort); };
    input.signal.addEventListener('abort', abort, { once: true });
    child.once('error', () => { if (!terminal) { terminal = true; cleanup(); reject(new Error('MuseScore ne peut pas être exécuté. Vérifiez le programme et ses permissions.')); } });
    child.once('close', code => {
      if (terminal) return; terminal = true; cleanup();
      if (input.signal.aborted) reject(new Error('Traitement MuseScore annulé.'));
      else if (timedOut) reject(new Error('Délai du traitement MuseScore dépassé. La sortie partielle reste exclue.'));
      else resolve({ code: code ?? -1, output, outputTruncated });
    });
  });
}
