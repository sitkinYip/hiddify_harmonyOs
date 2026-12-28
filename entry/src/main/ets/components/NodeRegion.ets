// Display hints only. These names are never used as outbound IDs or evidence of an exit IP.
const flags = new Set<string>((
  'ad ae af ag ai al am ao aq ar as at au aw ax az ba bb bd be bf bg bh bi bj bl bm bn bo bq br ' +
  'bs bt bv bw by bz ca cc cd cf cg ch ci ck cl cm cn co cr cu cv cw cx cy cz de dj dk dm do dz ' +
  'ec ee eg eh er es et fi fj fk fm fo fr ga gb gd ge gf gg gh gi gl gm gn gp gq gr gs gt gu gw ' +
  'gy hk hm hn hr ht hu id ie il im in io iq ir is it je jm jo jp ke kg kh ki km kn kp kr kw ky ' +
  'kz la lb lc li lk lr ls lt lu lv ly ma mc md me mf mg mh mk ml mm mn mo mp mq mr ms mt mu mv ' +
  'mw mx my mz na nc ne nf ng ni nl no np nr nu nz om pa pe pf pg ph pk pl pm pn pr ps pt pw py ' +
  'qa re ro rs ru rw sa sb sc sd se sg sh si sj sk sl sm sn so sr ss st sv sx sy sz tc td tf tg ' +
  'th tj tk tl tm tn to tr tt tv tw tz ua ug um us uy uz va vc ve vg vi vn vu wf ws ye yt za zm ' +
  'zw'
).split(' '));
export const NODE_REGIONS: string[] = Array.from(flags).map((code: string): string => code.toUpperCase());

// Regional indicator symbols are surrogate pairs in UTF-16. Keep the regex
// compatible with ArkTS runtimes without relying on Unicode property escapes.
const flagPair = /\uD83C[\uDDE6-\uDDFF]\uD83C[\uDDE6-\uDDFF]\uFE0F?/g;

function flagCode(pair: string): string {
  const offset = 0xDDE6 - 97;
  const code = String.fromCharCode(pair.charCodeAt(1) - offset, pair.charCodeAt(3) - offset);
  return flags.has(code) ? code : '';
}

// Longer names win, e.g. 中国香港 before 中国, and 印度尼西亚 before 印度.
const routes: string[] = [
  'hk|香港|中国香港|中國香港|港区|港區|hong kong|hongkong|hkg|ホンコン',
  'mo|澳门|澳門|中国澳门|中國澳門|macau|macao|mfm',
  'tw|台湾|台灣|臺灣|中国台湾|中國台灣|中國臺灣|台北|臺北|台中|高雄|新北|taiwan|taipei|tpe|twn',
  'cn|中国|中國|大陆|大陸|北京|上海|深圳|广州|廣州|china|beijing|shanghai|shenzhen|guangzhou|chn',
  'sg|新加坡|狮城|獅城|新国|新國|singapore|sgp|sin|シンガポール',
  'jp|日本|东京|東京|大阪|川崎|埼玉|福冈|福岡|japan|tokyo|osaka|jpn|nrt|tyo|kix',
  'kr|韩国|韓國|南韩|南韓|首尔|首爾|釜山|korea|south korea|seoul|kor|icn|한국|서울',
  'kp|朝鲜|朝鮮|北韓|north korea',
  'us|美国|美國|美西|美东|美東|美中|洛杉矶|洛杉磯|纽约|紐約|西雅图|西雅圖|圣何塞|聖荷西|硅谷|矽谷|旧金山|舊金山|芝加哥|达拉斯|達拉斯',
  'us|美利坚|美利堅|迈阿密|邁阿密|休斯顿|休士頓|美国西部|美国东部|美国中部|波特兰|波特蘭|拉斯维加斯|拉斯維加斯',
  'us|usa|united states|america|los angeles|seattle|new york|san francisco|san jose|las vegas|chicago|dallas|lax|nyc|sfo|sjc|iad',
  'ca|加拿大|多伦多|多倫多|温哥华|溫哥華|蒙特利尔|蒙特婁|canada|toronto|vancouver|montreal|yyz|yvr',
  'gb|英国|英國|伦敦|倫敦|曼彻斯特|曼徹斯特|英格兰|英格蘭|uk|united kingdom|britain|england|london|gbr|lhr',
  'de|德国|德國|法兰克福|法蘭克福|柏林|慕尼黑|germany|frankfurt|berlin|munich|deutschland|deu',
  'fr|法国|法國|巴黎|马赛|馬賽|france|paris|fra|marseille',
  'nl|荷兰|荷蘭|阿姆斯特丹|netherlands|holland|amsterdam|ams|nld',
  'au|澳大利亚|澳大利亞|澳洲|悉尼|雪梨|墨尔本|墨爾本|australia|sydney|melbourne|aus|syd',
  'nz|新西兰|新西蘭|紐西蘭|奥克兰|奧克蘭|new zealand|auckland|nzl',
  'in|印度|孟买|孟買|新德里|班加罗尔|班加羅爾|india|mumbai|delhi|bangalore|ind',
  'id|印度尼西亚|印度尼西亞|印尼|雅加达|雅加達|indonesia|jakarta|idn',
  'my|马来西亚|馬來西亞|大马|大馬|吉隆坡|malaysia|kuala lumpur|mys',
  'vn|越南|胡志明|河内|河內|vietnam|viet nam|hanoi|vnm',
  'th|泰国|泰國|曼谷|thailand|bangkok|tha',
  'ph|菲律宾|菲律賓|马尼拉|馬尼拉|philippines|manila|phl',
  'kh|柬埔寨|金边|金邊|cambodia', 'mm|缅甸|緬甸|myanmar', 'la|老挝|寮國|laos',
  'bd|孟加拉|bangladesh', 'pk|巴基斯坦|pakistan', 'lk|斯里兰卡|斯里蘭卡|sri lanka',
  'np|尼泊尔|尼泊爾|nepal', 'mn|蒙古|mongolia', 'kz|哈萨克斯坦|哈薩克|kazakhstan',
  'uz|乌兹别克|烏茲別克|uzbekistan', 'bt|不丹|bhutan', 'bn|文莱|汶萊|brunei',
  'ae|阿联酋|阿聯酋|阿拉伯联合酋长国|阿拉伯聯合大公國|迪拜|杜拜|uae|united arab emirates|dubai',
  'sa|沙特|沙烏地|saudi arabia', 'ir|伊朗|iran|tehran', 'il|以色列|israel|tel aviv',
  'tr|土耳其|伊斯坦布尔|伊斯坦堡|turkey|turkiye|istanbul', 'qa|卡塔尔|卡達|qatar',
  'ru|俄罗斯|俄羅斯|俄国|俄國|莫斯科|圣彼得堡|聖彼得堡|russia|moscow|rus|россия|москва',
  'it|意大利|義大利|米兰|米蘭|罗马|羅馬|italy|milan|rome|italia|ita',
  'es|西班牙|马德里|馬德里|巴塞罗那|巴塞隆納|spain|madrid|barcelona|españa|esp',
  'pt|葡萄牙|里斯本|portugal|lisbon', 'ie|爱尔兰|愛爾蘭|都柏林|ireland|dublin',
  'ch|瑞士|苏黎世|蘇黎世|switzerland|zurich|zürich|swiss',
  'at|奥地利|奧地利|维也纳|維也納|austria|vienna', 'be|比利时|比利時|布鲁塞尔|布魯塞爾|belgium|brussels',
  'se|瑞典|斯德哥尔摩|斯德哥爾摩|sweden|stockholm', 'no|挪威|奥斯陆|奧斯陸|norway|oslo',
  'fi|芬兰|芬蘭|赫尔辛基|赫爾辛基|finland|helsinki', 'dk|丹麦|丹麥|哥本哈根|denmark|copenhagen',
  'is|冰岛|冰島|iceland', 'lu|卢森堡|盧森堡|luxembourg', 'pl|波兰|波蘭|华沙|華沙|poland|warsaw',
  'ro|罗马尼亚|羅馬尼亞|romania', 'bg|保加利亚|保加利亞|bulgaria', 'hu|匈牙利|hungary',
  'ua|乌克兰|烏克蘭|基辅|基輔|ukraine|kyiv|kiev', 'by|白俄罗斯|白俄羅斯|belarus',
  'rs|塞尔维亚|塞爾維亞|serbia', 'cz|捷克|布拉格|czechia|czech republic|prague',
  'gr|希腊|希臘|greece', 'md|摩尔多瓦|摩爾多瓦|moldova', 'lt|立陶宛|lithuania',
  'lv|拉脱维亚|拉脫維亞|latvia', 'ee|爱沙尼亚|愛沙尼亞|estonia', 'ge|格鲁吉亚|喬治亞|georgia',
  'mx|墨西哥|mexico', 'br|巴西|圣保罗|聖保羅|brazil|brasil|sao paulo|são paulo|bra',
  'ar|阿根廷|argentina', 'cl|智利|chile', 'co|哥伦比亚|哥倫比亞|colombia', 'pe|秘鲁|秘魯|peru',
  'za|南非|约翰内斯堡|約翰尼斯堡|south africa|johannesburg', 'eg|埃及|开罗|開羅|egypt|cairo',
  'ng|尼日利亚|奈及利亞|nigeria', 'ke|肯尼亚|肯亞|kenya', 'ma|摩洛哥|morocco'
];

// Exact English words or phrases, and longest matching names in scripts
// without word spaces. The alternation uses only the literals above.
const hints = new Map<string, string>();
for (const row of routes) {
  const values = row.split('|');
  for (let i = 1; i < values.length; i++) {
    hints.set(values[i], values[0]);
  }
}
const names = Array.from(hints.keys()).sort((a: string, b: string): number => b.length - a.length);
const phrases = names.filter((name: string): boolean => /^[a-z]/.test(name));
const local = names.filter((name: string): boolean => !/^[a-z]/.test(name));
const phrasePattern = new RegExp('\\b(' + phrases.join('|') + ')\\b', 'g');
const localPattern = new RegExp(local.join('|'), 'g');
const shortCodes = new Map<string, string>([
  ['港', 'hk'], ['台', 'tw'], ['臺', 'tw'], ['日', 'jp'], ['韩', 'kr'], ['韓', 'kr'],
  ['美', 'us'], ['新', 'sg'], ['英', 'gb'], ['德', 'de'], ['法', 'fr'], ['俄', 'ru']
]);

// Do not mistake protocol names, common abbreviations or usage figures for countries.
const reserved = new Set<string>('ss ws cf tv ai io ad cd tg'.split(' '));
const words = new Set<string>('am as at be by do id in is it me my no so to us we'.split(' '));

function detect(part: string): string {
  const regions = new Set<string>();
  for (const pair of part.match(flagPair) ?? []) {
    const code = flagCode(pair);
    if (code) {
      regions.add(code);
    }
  }
  if (regions.size > 0) {
    return regions.size === 1 ? Array.from(regions)[0] : '';
  }
  const normalized = part.replace(/_/g, ' ').replace(/\bCN2\b/gi, ' ')
    .replace(/\d+(?:\.\d+)?\s*[TGMK]B(?:PS)?\b/gi, ' ');
  const lower = normalized.toLowerCase();
  const latin = lower.replace(/[^a-zñüã]+/g, ' ');
  const nativeNames: string[] = lower.match(localPattern) ?? [];
  const latinNames: string[] = latin.match(phrasePattern) ?? [];
  const matches = nativeNames.concat(latinNames);
  for (const match of matches) {
    const code = hints.get(match);
    if (code) {
      regions.add(code);
    }
  }
  // Prefer a spelled out location over an ambiguous two-letter identifier.
  if (!regions.size) {
    for (const token of normalized.match(/[a-zA-Z]+|[\u3400-\u9fff]+/g) ?? []) {
      const shortcut = shortCodes.get(token);
      if (shortcut) {
        regions.add(shortcut);
      }
      const code = token.toLowerCase();
      if (flags.has(code) && !reserved.has(code) &&
        (!words.has(code) || token === token.toUpperCase() || /^[A-Za-z]{2}[-_ ]*\d*$/.test(normalized.trim()))) {
        regions.add(code);
      }
    }
  }
  return regions.size === 1 ? Array.from(regions)[0] : '';
}

export function nodeRegion(label: string): string {
  const legs = label.split(/[-=]+>|[→➜➡⟶]|中转至|中轉至|\s+to\s+/i);
  return detect(legs[legs.length - 1]);
}

export interface FlagCountries {
  main: string;
  server: string;
  split: boolean;
}

// v6.2.1 OutboundInfoFlag.flagCountries uses two flags only if the
// *measured* server and exit differ. A name hint cannot supply either half.
// Restrict both resource paths to the locally installed flag set.
export function flagCountries(label: string, server: string, exit: string, style: string): FlagCountries {
  const first = server.trim().toLowerCase();
  const last = exit.trim().toLowerCase();
  const entry = flags.has(first) ? first : '';
  const egress = flags.has(last) ? last : '';
  const dual = style !== 'server' && style !== 'exit' && !!entry && !!egress && entry !== egress;
  let main = style === 'server' ? entry || egress : egress;
  if (!main && style !== 'exit') {
    main = entry;
  }
  return { main: main || nodeRegion(label), server: dual ? entry : '', split: dual && style === 'both' };
}

export function nodeLabel(label: string): string {
  const pairs = label.match(flagPair);
  if (!pairs) {
    return label;
  }
  const code = nodeRegion(label);
  if (!code) {
    return label;
  }
  const clean = label.replace(flagPair, (pair: string): string => flagCode(pair) === code ? '' : pair)
    .trim().replace(/ {2,}/g, ' ');
  if (/([-=]+>|[→➜➡⟶]|中转至|中轉至|\s+to)$/i.test(clean)) {
    return clean + ' ' + code.toUpperCase();
  }
  return clean || code.toUpperCase();
}
