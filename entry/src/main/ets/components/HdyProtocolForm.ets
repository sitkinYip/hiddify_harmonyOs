import { ProtocolDraft } from '../profiles/ProtocolDraft';
import { ProtocolField } from '../profiles/ProtocolSchema';

const TITLES: Record<string, string> = {
  'wireguard': 'WireGuard', 'openvpn-client': 'OpenVPN', 'sstp-client': 'SSTP',
  'vless': 'VLESS', 'vmess': 'VMess', 'trojan': 'Trojan', 'shadowsocks': 'Shadowsocks', 'hysteria2': 'Hysteria 2',
  'tuic': 'TUIC', 'anytls': 'AnyTLS', 'hysteria': 'Hysteria', 'snell': 'Snell', 'socks': 'SOCKS', 'http': 'HTTP',
  'ssh': 'SSH', 'shadowtls': 'ShadowTLS', 'juicity': 'Juicity', 'trusttunnel': 'TrustTunnel', 'mieru': 'Mieru',
  'awg': 'AmneziaWG (AWG)'
};

const LABELS: Record<string, string> = {
  'user': '用户名', 'host_key': '主机公钥', 'private_key_passphrase': '私钥口令', 'host_key_algorithms': '主机密钥算法',
  'client_version': '客户端版本', 'mac': '消息认证算法', 'kex_algorithm': '密钥交换算法', 'portBindings': '端口绑定',
  'handshake_mode': '握手方式', 'multiplexing': '多路复用', 'health_check': '健康检查', 'underlay': '独立 UDP',
  'pinned_certchain_sha256': '证书链 SHA-256', 'quic_congestion_control': 'QUIC 拥塞控制', 'awg': 'AmneziaWG 参数',
  'detour': '前置节点名称', 'address': '接口地址', 'private_key': '私钥', 'peers': '对端',
  'servers': '服务器列表', 'workers': '工作线程', 'mtu': 'MTU', 'auth_methods': '认证方式',
  'data_ciphers': '数据加密方式', 'eap_tls': 'EAP-TLS',
  'tag': '名称', 'name': '名称', 'server': '服务器', 'server_port': '端口', 'port': '端口', 'version': '版本',
  'uuid': 'UUID', 'username': '用户名', 'password': '密码', 'psk': '预共享密钥', 'userkey': '用户密钥',
  'method': '加密方式', 'cipher': '加密方式', 'security': '加密方式', 'scy': '加密方式', 'encryption': '加密',
  'flow': '流控', 'alter_id': 'Alter ID', 'alterId': 'Alter ID', 'aid': 'Alter ID', 'v': '版本',
  'auth_str': '认证密码', 'auth-str': '认证密码', 'auth': '认证信息', 'auth_str_encoded': '认证信息（Base64）',
  'plugin': '插件', 'plugin-opts': '插件参数', 'plugin_opts': '插件参数',
  'packet_encoding': '数据包编码', 'packetEncoding': '数据包编码', 'network': '网络类型', 'udp': 'UDP',
  'authenticated_length': '长度认证', 'global_padding': '全局填充', 'server_ports': '跳跃端口',
  'hop_interval': '跳跃间隔', 'hop_interval_max': '最大跳跃间隔',
  'up': '上行速率', 'down': '下行速率', 'upmbps': '上行速率（Mbps）', 'downmbps': '下行速率（Mbps）',
  'up_mbps': '上行速率（Mbps）', 'down_mbps': '下行速率（Mbps）', 'idle_timeout': '空闲超时',
  'connection_rotation_interval': '连接轮换间隔', 'keep_alive_period': '保活周期',
  'max_concurrent_streams': '最大并发流数', 'initial_packet_size': '初始包大小',
  'disable_path_mtu_discovery': '禁用路径 MTU 探测', 'disable_version_fallback': '禁用版本回退',
  'stream_receive_window': '流接收窗口', 'connection_receive_window': '连接接收窗口',
  'obfs': '混淆', 'obfs_mode': '混淆模式', 'obfs_host': '混淆主机', 'obfs-host': '混淆主机',
  'obfs.type': '混淆类型', 'obfs.password': '混淆密码', 'obfs-password': '混淆密码',
  'obfs.min_packet_size': '最小包大小', 'obfs.max_packet_size': '最大包大小',
  'mode': '模式', 'reuse': '复用连接', 'congestion_control': '拥塞控制', 'udp_relay_mode': 'UDP 中继模式',
  'udp_over_stream': '通过流传输 UDP', 'zero_rtt_handshake': '0-RTT 握手', 'heartbeat': '心跳间隔',
  'udp_over_tcp.enabled': 'UDP over TCP', 'udp_over_tcp.version': 'UDP over TCP 版本',
  'idle_session_check_interval': '空闲会话检查间隔', 'idle_session_timeout': '空闲会话超时',
  'min_idle_session': '最少空闲会话数', 'client_metadata': '客户端元数据',
  'tls': 'TLS', 'tls.enabled': '启用 TLS', 'tls.disable_sni': '禁用 SNI',
  'tls.server_name': '服务器名称（SNI）', 'servername': '服务器名称（SNI）', 'peer': '服务器名称（SNI）',
  'sni': '服务器名称（SNI）', 'insecure': '跳过证书验证', 'tls.insecure': '跳过证书验证',
  'skip-cert-verify': '跳过证书验证', 'alpn': 'ALPN', 'tls.alpn': 'ALPN',
  'tls.min_version': '最低 TLS 版本', 'tls.max_version': '最高 TLS 版本',
  'tls.cipher_suites': '密码套件', 'tls.curve_preferences': '椭圆曲线',
  'tls.certificate': '服务器证书', 'tls.client_certificate': '客户端证书', 'tls.client_key': '客户端私钥',
  'tls.certificate_sha256': '证书 SHA-256', 'tls.certificate_public_key_sha256': '证书公钥 SHA-256',
  'tls.fragment': 'TLS 分片', 'tls.fragment_fallback_delay': '分片回退延迟', 'tls.record_fragment': '记录层分片',
  'tls.handshake_timeout': '握手超时', 'tls.ech.enabled': '启用 ECH', 'tls.ech.config': 'ECH 配置',
  'tls.ech.query_server_name': 'ECH 查询域名', 'tls.utls.enabled': '启用 uTLS',
  'tls.utls.fingerprint': '客户端指纹', 'client-fingerprint': '客户端指纹', 'fp': '客户端指纹',
  'tls.reality.enabled': '启用 REALITY', 'tls.reality.public_key': 'REALITY 公钥',
  'tls.reality.short_id': 'REALITY 短 ID', 'tls.reality.key_share': 'REALITY 密钥共享',
  'pbk': 'REALITY 公钥', 'sid': 'REALITY 短 ID', 'ech': 'ECH', 'pcs': '证书 SHA-256',
  'cipherSuites': '密码套件', 'fragment': 'TLS 分片', 'q.security': '传输安全',
  'headers': '请求头', 'host': '主机名', 'path': '路径', 'serviceName': '服务名称', 'headerType': '请求头类型',
  'q.type': '传输方式', 'transport.type': '传输方式', 'transport.method': '请求方法', 'service_name': '服务名称',
  'max_early_data': '最大早期数据', 'early_data_header_name': '早期数据请求头', 'ping_timeout': '探测超时',
  'permit_without_stream': '无数据流时保活', 'uplink_capacity': '上行容量', 'downlink_capacity': '下行容量',
  'multiplex.enabled': '启用多路复用', 'multiplex.protocol': '复用协议', 'multiplex.max_connections': '最大连接数',
  'multiplex.min_streams': '最小流数', 'multiplex.max_streams': '最大流数', 'multiplex.padding': '填充',
  'multiplex.brutal.enabled': '启用 Brutal', 'multiplex.brutal.up_mbps': '上行速率（Mbps）',
  'multiplex.brutal.down_mbps': '下行速率（Mbps）', 'muxType': '复用协议', 'muxMaxC': '最大连接数',
  'muxSMax': '最大流数', 'mux': '最小流数', 'muxPad': '填充', 'muxUp': '上行速率（Mbps）', 'muxDown': '下行速率（Mbps）',
  'bind_interface': '绑定网卡', 'inet4_bind_address': '绑定 IPv4 地址', 'inet6_bind_address': '绑定 IPv6 地址',
  'routing_mark': '路由标记', 'reuse_addr': '重用地址', 'connect_timeout': '连接超时', 'tcp_fast_open': 'TCP 快速打开',
  'tcp_multi_path': '多路径 TCP', 'disable_tcp_keep_alive': '禁用 TCP 保活', 'tcp_keep_alive': 'TCP 保活时间',
  'tcp_keep_alive_interval': 'TCP 保活间隔', 'udp_fragment': 'UDP 分片', 'network_strategy': '网络策略',
  'network_type': '网络接口类型', 'fallback_network_type': '备用网络类型', 'fallback_delay': '回退延迟',
  'domain_resolver.server': 'DNS 服务器', 'domain_resolver.timeout': '超时', 'domain_resolver.strategy': '解析策略',
  'domain_resolver.disable_cache': '禁用缓存', 'domain_resolver.disable_optimistic_cache': '禁用乐观缓存',
  'domain_resolver.rewrite_ttl': '重写 TTL', 'domain_resolver.client_subnet': '客户端子网'
};

function label(field: ProtocolField): string {
  if (field.key === 'auth' && field.kind === 'text') {
    return LABELS['auth_str_encoded'];
  }
  const key = field.key.replace(/^transport\.download\./, '');
  return LABELS[key] ?? LABELS[key.replace(/^(q|transport)\./, '')] ?? key;
}

function placeholder(field: ProtocolField): string {
  if (field.key === 'server') {
    return '域名或 IP 地址';
  }
  if (field.key === 'server_port' || field.key === 'port') {
    return field.kind === 'text' ? '例如 443,20000-30000' : '1–65535';
  }
  if (field.kind === 'json') {
    return 'JSON';
  }
  if (field.kind === 'duration') {
    return '例如 5s';
  }
  if (field.kind === 'list') {
    return field.key === 'network' ? 'tcp 或 udp，每行一项' : '每行一项';
  }
  return '';
}

function inputType(field: ProtocolField): InputType {
  if (/(password|auth[-_]?str|auth|uuid|psk|userkey|token|secrets|private_key|private_key_passphrase)$/.test(field.key)) {
    return InputType.Password;
  }
  return field.kind === 'number' ? InputType.Number : InputType.Normal;
}

function options(values: string[], names: boolean = false): SelectOption[] {
  return values.map((v: string): SelectOption => {
    const item: SelectOption = { value: names ? TITLES[v] : (v || '默认') };
    return item;
  });
}

@Component
export struct HdyProtocolForm {
  form: ProtocolDraft = new ProtocolDraft();
  onSource?: () => void;
  onPicking?: (active: boolean) => void;
  @State private protocol: string = 'vless';
  @State private groups: string[] = [];
  @State private active: string = '基本';
  @State private fields: ProtocolField[] = [];
  @State private preset: number = 0;
  @State private picking: boolean = false;
  @State private query: string = '';
  private available: string[] = [];
  private scroller: Scroller = new Scroller();

  aboutToAppear(): void {
    this.available = this.form.protocols();
    this.picking = this.form.isNew;
    this.protocol = this.form.protocol;
    this.refresh('基本');
  }

  private refresh(group: string): void {
    this.groups = this.form.sections();
    this.active = this.groups.includes(group) ? group : '基本';
    this.fields = this.form.items(this.active);
  }

  private changeGroup(group: string): void {
    this.getUIContext().getFocusController().clearFocus();
    this.refresh(group);
    this.scroller.scrollEdge(Edge.Top);
  }

  private choices(field: ProtocolField): string[] {
    const values = (field.options ?? []).filter((s: string): boolean => !!s);
    const text = this.form.value(field.key);
    if (text && !values.includes(text)) {
      values.push(text);
    }
    return [''].concat(values);
  }

  @Builder
  protocolPicker() {
    Search({ value: this.query, placeholder: '搜索协议' }).height(46).id('hdy-protocol-search')
      .onChange((value: string): void => { this.query = value; })
    List({ space: 6 }) {
      ForEach(this.available.filter((key: string): boolean =>
        (key + ' ' + TITLES[key]).toLowerCase().includes(this.query.trim().toLowerCase())), (key: string) => {
        ListItem() {
          Row({ space: 10 }) {
            Text(TITLES[key] || key).layoutWeight(1).fontSize(17).fontColor($r('app.color.ui_text'))
            SymbolGlyph($r('sys.symbol.chevron_right')).fontSize('16vp').fontColor([$r('app.color.ui_secondary')])
          }.width('100%').constraintSize({ minHeight: 52 }).padding({ left: 16, right: 16 }).borderRadius(16)
          .backgroundColor($r('app.color.ui_surface')).id('hdy-protocol-pick-' + key)
          .onClick((): void => {
            this.getUIContext().getFocusController().clearFocus();
            this.form.select(key);
            this.protocol = this.form.protocol;
            this.refresh('基本');
            this.onPicking?.(false);
            this.getUIContext().animateTo({ duration: 180, curve: Curve.EaseOut }, (): void => {
              this.picking = false;
            });
          })
        }
      }, (key: string): string => key)
    }.width('100%').layoutWeight(1).scrollBar(BarState.Off)
    .transition(TransitionEffect.OPACITY)
  }

  @Builder
  stepControls() {
    Row({ space: 10 }) {
      Button('上一步').height(44).id('hdy-protocol-prev')
        .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
        .onClick((): void => {
          const index = this.groups.indexOf(this.active);
          if (index > 0) {
            this.changeGroup(this.groups[index - 1]);
          } else {
            this.query = '';
            this.picking = true;
            this.onPicking?.(true);
          }
        })
      Blank()
      Text((this.groups.indexOf(this.active) + 1) + ' / ' + this.groups.length)
        .fontSize(14).fontColor($r('app.color.ui_secondary'))
      if (this.groups.indexOf(this.active) < this.groups.length - 1) {
        Button('下一步').height(44).id('hdy-protocol-next')
          .backgroundColor($r('app.color.ui_container')).fontColor($r('app.color.ui_accent'))
          .onClick((): void => this.changeGroup(this.groups[this.groups.indexOf(this.active) + 1]))
      }
    }.width('100%')
  }

  @Builder
  protocolRow() {
    Row({ space: 8 }) {
      if (this.form.isNew) {
        Select(options(this.available, true))
          .id('hdy-protocol-select')
          .selected(this.available.indexOf(this.protocol))
          .value(TITLES[this.protocol])
          .fontColor($r('app.color.ui_accent'))
          .backgroundColor($r('app.color.ui_surface'))
          .constraintSize({ minHeight: 44 })
          .accessibilityText('协议，' + TITLES[this.protocol])
          .onSelect((i: number): void => {
            if (i >= 0 && i < this.available.length) {
              this.form.select(this.available[i]);
              this.protocol = this.form.protocol;
              this.changeGroup('基本');
            }
          })
      } else {
        Text(TITLES[this.protocol])
          .fontSize(18)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.ui_text'))
      }
      Blank()
      if (this.onSource) {
        Button('编辑原文')
          .id('hdy-protocol-source')
          .fontSize(15).height(44)
          .padding({ left: 14, right: 14 })
          .fontColor($r('app.color.ui_accent'))
          .backgroundColor($r('app.color.ui_container'))
          .onClick((): void => this.onSource?.())
      }
    }
    .width('100%')
    .constraintSize({ minHeight: 44 })
  }

  @Builder
  groupRow() {
    Scroll() {
      Row({ space: 4 }) {
        ForEach(this.groups, (name: string) => {
          Button(name)
            .id('hdy-protocol-group-' + name)
            .height(44)
            .fontSize(15)
            .padding({ left: 15, right: 15 })
            .fontColor(name === this.active ? $r('app.color.ui_accent') : $r('app.color.ui_secondary'))
            .backgroundColor(name === this.active ? $r('app.color.ui_container') : Color.Transparent)
            .accessibilityText((name === this.active ? '已选，' : '') + name)
            .animation({ duration: 180, curve: Curve.EaseInOut })
            .onClick((): void => this.changeGroup(name))
        }, (name: string): string => name)
      }
    }
    .align(Alignment.Start)
    .scrollable(ScrollDirection.Horizontal)
    .scrollBar(BarState.Off)
    .height(46)
    .width('100%')
  }

  @Builder
  field(field: ProtocolField) {
    if (field.kind === 'switch') {
      Row({ space: 10 }) {
        Text(label(field)).fontSize(16).fontColor($r('app.color.ui_text')).layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.form.value(field.key) === 'true' })
          .id('hdy-protocol-' + field.key)
          .selectedColor($r('app.color.ui_accent'))
          .accessibilityText(label(field))
          .onChange((on: boolean): void => {
            this.form.set(field.key, String(on));
            if (on && field.key === 'tls.reality.enabled') {
              this.preset++;
            }
          })
      }
      .constraintSize({ minHeight: 46 })
      .width('100%')
      .padding({ left: 4, right: 4 })
    } else {
      Column({ space: 6 }) {
        Text(label(field))
          .fontSize(14).fontColor($r('app.color.ui_secondary'))
          .margin({ left: 4 })
        if (field.options) {
          Select(options(this.choices(field)))
            .id('hdy-protocol-' + field.key)
            .selected(this.choices(field).indexOf(this.form.value(field.key)))
            .value(this.form.value(field.key) || '默认')
            .accessibilityDescription(label(field))
            .width('100%')
            .constraintSize({ minHeight: 48 })
            .font({ size: 15 })
            .fontColor($r('app.color.ui_accent'))
            .backgroundColor($r('app.color.ui_surface'))
            .onSelect((i: number): void => {
              const values = this.choices(field);
              if (i >= 0 && i < values.length) {
                this.form.set(field.key, values[i]);
                this.refresh(this.active);
              }
            })
        } else if (field.kind === 'list' || field.kind === 'json') {
          TextArea({ text: this.form.value(field.key), placeholder: placeholder(field) })
            .id('hdy-protocol-' + field.key)
            .enableAutoFill(false)
            .accessibilityDescription(label(field))
            .barState(BarState.Off)
            .maxLines(5)
            .constraintSize({ minHeight: 56, maxHeight: 160 })
            .fontSize(15).borderRadius(14).padding(14)
            .backgroundColor($r('app.color.ui_surface'))
            .onChange((s: string): void => this.form.set(field.key, s))
        } else {
          TextInput({ text: this.form.value(field.key), placeholder: placeholder(field) })
            .id('hdy-protocol-' + field.key)
            .type(inputType(field))
            .enableAutoFill(false)
            .accessibilityDescription(label(field))
            .height(50).fontSize(15).borderRadius(14)
            .backgroundColor($r('app.color.ui_surface'))
            .onChange((s: string): void => this.form.set(field.key, s))
        }
      }
      .alignItems(HorizontalAlign.Start)
      .width('100%')
    }
  }

  @Builder
  editor() {
    Column({ space: 8 }) {
      this.protocolRow()
      this.groupRow()
      if (this.protocol === 'ssh' && this.active === '基本') {
        Text('请向管理员核实主机公钥，连接时将校验服务器身份。').fontSize(14)
          .fontColor($r('app.color.ui_secondary')).width('100%')
      }
      Scroll(this.scroller) {
        Column({ space: 14 }) {
          ForEach(this.fields, (item: ProtocolField) => {
            this.field(item)
          }, (item: ProtocolField): string =>
            this.protocol + ':' + item.key + ':' + item.kind + ':' + this.preset)
        }
        .width('100%')
        .padding({ top: 4, bottom: 12 })
      }
      .align(Alignment.Top)
      .scrollBar(BarState.Off)
      .width('100%')
      .layoutWeight(1)
      if (this.form.isNew) {
        this.stepControls()
      }
    }
    .width('100%')
    .height('100%')
  }

  build() {
    Column({ space: 8 }) {
      if (this.picking) {
        this.protocolPicker()
      } else {
        this.editor()
      }
    }.width('100%').height('100%')
  }
}
