interface HiddifyNative {
  /** VPN extension only. Register before starting the tunnel. Return an empty string on an unknown owner. */
  registerOwnerFinder(callback: (protocol: number, localAddress: string, localPort: number,
    remoteAddress: string, remotePort: number) => string): boolean;
  unregisterOwnerFinder(): void;
  /** Only during the temporary read grant from a successful system PasteButton click. */
  readPaste(): Promise<string[]>;
  /** Runs the isolated Go packet test. Only 42 means the check passed. */
  check(): Promise<number>;
  /** Borrows the VPN descriptor. The extension retains ownership of the original. */
  start(fd: number): Promise<number>;
  /**
   * JSON with code, nodes, types, optional locked, and separate counts for
   * invalid, unsupported, dependent and filtered entries. The optional
   * reason is a fixed identifier, never raw parser output or a profile URI.
   */
  parse(content: string): Promise<string>;
  unlock(content: string, password: string): Promise<string>;
  validateRules(data: ArrayBuffer, binary: boolean): Promise<number>;
  seed(): Promise<string>;
  hostID(seed: string, host: string): Promise<string>;
  digest(input: string): Promise<string>;
  stats(): Promise<string>;
  hasReply(port: number): Promise<number>;
  connect(fd: number, content: string, node: string, workDir: string): Promise<number>;
  // -2 is reserved for a proxy-only session with no system VPN descriptor.
  connectWithOptions(fd: number, content: string, selected: string, dir: string, settings: string): Promise<number>;
  /** JSON request and response. Test results are indexed in parse() order. */
  command(json: string): Promise<string>;
  stop(): Promise<number>;
}

declare const core: HiddifyNative;
export default core;
