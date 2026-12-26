// Simple Icons 16.41.0. See docs/simple-icons-notice.md for source and brand notices.
// This fallback is for display only. Do not infer identity or permissions from a label.
// Keep the colour with the icon. Compiled resources may lack a symbolic name.
// Darken only light colours for 3:1 contrast on white. Comments show source RGB.
export interface AppMark {
  icon: Resource;
  color: string;
}

export function appMark(label: string, bundleName: string): AppMark | undefined {
  switch (bundleName) {
    case 'com.tencent.wechat': return { icon: $r('app.media.hdy_app_wechat'), color: '#06AB55' }; // #07C160
    case 'com.alipay.mobile.client': return { icon: $r('app.media.hdy_app_alipay'), color: '#1677FF' };
    case 'com.taobao.taobao4hmos': return { icon: $r('app.media.hdy_app_taobao'), color: '#E94F20' };
    case 'com.baidu.baiduapp': return { icon: $r('app.media.hdy_app_baidu'), color: '#2932E1' };
    case 'com.tencent.mqq': return { icon: $r('app.media.hdy_app_qq'), color: '#1A9FD8' }; // #1EBAFC
    case 'com.sankuai.hmeituan': return { icon: $r('app.media.hdy_app_meituan'), color: '#B29100' }; // #FFD100
    case 'com.xingin.xhs_hos': return { icon: $r('app.media.hdy_app_xiaohongshu'), color: '#FF2442' };
    case 'com.sina.weibo.stage': return { icon: $r('app.media.hdy_app_sinaweibo'), color: '#E6162D' };
  }
  switch (label.trim().replace(/\s+/g, ' ').toLowerCase()) {
    case 'wechat':
    case '微信':
    case 'weixin':
      return { icon: $r('app.media.hdy_app_wechat'), color: '#06AB55' }; // #07C160
    case 'qq':
    case '腾讯qq':
    case '騰訊qq':
      return { icon: $r('app.media.hdy_app_qq'), color: '#1A9FD8' }; // #1EBAFC
    case 'alipay':
    case '支付宝':
    case '支付寶':
      return { icon: $r('app.media.hdy_app_alipay'), color: '#1677FF' };
    case 'bilibili':
    case '哔哩哔哩':
    case '嗶哩嗶哩':
      return { icon: $r('app.media.hdy_app_bilibili'), color: '#00A0D5' }; // #00A1D6
    case 'xiaohongshu':
    case '小红书':
    case '小紅書':
    case 'rednote':
      return { icon: $r('app.media.hdy_app_xiaohongshu'), color: '#FF2442' };
    case 'tiktok':
      return { icon: $r('app.media.hdy_app_tiktok'), color: '#000000' };
    case 'taobao':
    case '淘宝':
    case '淘寶':
    case '手机淘宝':
    case '手機淘寶':
      return { icon: $r('app.media.hdy_app_taobao'), color: '#E94F20' };
    case 'sina weibo':
    case '微博':
    case '新浪微博':
    case 'weibo':
      return { icon: $r('app.media.hdy_app_sinaweibo'), color: '#E6162D' };
    case 'baidu':
    case '百度':
    case '手机百度':
      return { icon: $r('app.media.hdy_app_baidu'), color: '#2932E1' };
    case 'netease cloud music':
    case '网易云音乐':
    case '網易雲音樂':
      return { icon: $r('app.media.hdy_app_neteasecloudmusic'), color: '#D43C33' };
    case 'zhihu':
    case '知乎':
      return { icon: $r('app.media.hdy_app_zhihu'), color: '#0084FF' };
    case 'meituan':
    case '美团':
    case '美團':
      return { icon: $r('app.media.hdy_app_meituan'), color: '#B29100' }; // #FFD100
    case 'alibaba cloud':
    case '阿里云':
    case '阿里雲':
      return { icon: $r('app.media.hdy_app_alibabacloud'), color: '#F96700' }; // #FF6A00
    case 'telegram':
    case 'telegram messenger':
      return { icon: $r('app.media.hdy_app_telegram'), color: '#259EDB' }; // #26A5E4
    case 'discord':
      return { icon: $r('app.media.hdy_app_discord'), color: '#5865F2' };
    case 'whatsapp':
    case 'whatsapp messenger':
      return { icon: $r('app.media.hdy_app_whatsapp'), color: '#1EAA52' }; // #25D366
    case 'messenger':
      return { icon: $r('app.media.hdy_app_messenger'), color: '#0866FF' };
    case 'instagram':
      return { icon: $r('app.media.hdy_app_instagram'), color: '#FF0069' };
    case 'threads':
      return { icon: $r('app.media.hdy_app_threads'), color: '#000000' };
    case 'facebook':
      return { icon: $r('app.media.hdy_app_facebook'), color: '#0866FF' };
    case 'snapchat':
      return { icon: $r('app.media.hdy_app_snapchat'), color: '#9B9900' }; // #FFFC00
    case 'mastodon':
      return { icon: $r('app.media.hdy_app_mastodon'), color: '#6364FF' };
    case 'signal':
      return { icon: $r('app.media.hdy_app_signal'), color: '#3B45FD' };
    case 'reddit':
      return { icon: $r('app.media.hdy_app_reddit'), color: '#FF4500' };
    case 'x':
      return { icon: $r('app.media.hdy_app_x'), color: '#000000' };
    case 'line':
      return { icon: $r('app.media.hdy_app_line'), color: '#00AD00' }; // #00C300
    case 'kakaotalk':
      return { icon: $r('app.media.hdy_app_kakaotalk'), color: '#B49100' }; // #FFCD00
    case 'viber':
      return { icon: $r('app.media.hdy_app_viber'), color: '#7360F2' };
    case 'zoom':
    case 'zoom workplace':
      return { icon: $r('app.media.hdy_app_zoom'), color: '#0B5CFF' };
    case 'gmail':
      return { icon: $r('app.media.hdy_app_gmail'), color: '#EA4335' };
    case 'google':
      return { icon: $r('app.media.hdy_app_google'), color: '#4285F4' };
    case 'google play':
      return { icon: $r('app.media.hdy_app_googleplay'), color: '#414141' };
    case 'google maps':
    case 'google 地图':
    case 'google 地圖':
    case '谷歌地图':
      return { icon: $r('app.media.hdy_app_googlemaps'), color: '#4285F4' };
    case 'google photos':
    case 'google 相册':
    case 'google 相簿':
      return { icon: $r('app.media.hdy_app_googlephotos'), color: '#4285F4' };
    case 'google drive':
    case 'google 云端硬盘':
    case 'google 雲端硬碟':
      return { icon: $r('app.media.hdy_app_googledrive'), color: '#4285F4' };
    case 'google chrome':
    case 'chrome':
    case '谷歌浏览器':
      return { icon: $r('app.media.hdy_app_googlechrome'), color: '#4285F4' };
    case 'google gemini':
    case 'gemini':
      return { icon: $r('app.media.hdy_app_googlegemini'), color: '#8E75B2' };
    case 'youtube':
      return { icon: $r('app.media.hdy_app_youtube'), color: '#FF0000' };
    case 'youtube music':
      return { icon: $r('app.media.hdy_app_youtubemusic'), color: '#FF0000' };
    case 'google translate':
    case 'google 翻译':
    case 'google 翻譯':
    case '谷歌翻译':
      return { icon: $r('app.media.hdy_app_googletranslate'), color: '#4285F4' };
    case 'google meet':
      return { icon: $r('app.media.hdy_app_googlemeet'), color: '#00897B' };
    case 'google calendar':
    case 'google 日历':
    case 'google 日曆':
      return { icon: $r('app.media.hdy_app_googlecalendar'), color: '#4285F4' };
    case 'notion':
      return { icon: $r('app.media.hdy_app_notion'), color: '#000000' };
    case 'proton mail':
      return { icon: $r('app.media.hdy_app_protonmail'), color: '#6D4AFF' };
    case 'proton vpn':
      return { icon: $r('app.media.hdy_app_protonvpn'), color: '#4CA483' }; // #66DEB1
    case 'firefox':
    case '火狐浏览器':
    case 'firefox 浏览器':
      return { icon: $r('app.media.hdy_app_firefox'), color: '#F36B36' }; // #FF7139
    case 'duckduckgo':
      return { icon: $r('app.media.hdy_app_duckduckgo'), color: '#DE5833' };
    case 'brave':
      return { icon: $r('app.media.hdy_app_brave'), color: '#FB542B' };
    case 'opera':
      return { icon: $r('app.media.hdy_app_opera'), color: '#FF1B2D' };
    case 'bitwarden':
      return { icon: $r('app.media.hdy_app_bitwarden'), color: '#175DDC' };
    case 'dropbox':
      return { icon: $r('app.media.hdy_app_dropbox'), color: '#0061FF' };
    case 'github':
      return { icon: $r('app.media.hdy_app_github'), color: '#181717' };
    case 'gitlab':
      return { icon: $r('app.media.hdy_app_gitlab'), color: '#F56A25' }; // #FC6D26
    case 'spotify':
      return { icon: $r('app.media.hdy_app_spotify'), color: '#18AB4D' }; // #1ED760
    case 'soundcloud':
      return { icon: $r('app.media.hdy_app_soundcloud'), color: '#FF5500' };
    case 'netflix':
    case '奈飞':
    case '網飛':
      return { icon: $r('app.media.hdy_app_netflix'), color: '#E50914' };
    case 'steam':
      return { icon: $r('app.media.hdy_app_steam'), color: '#000000' };
    case 'twitch':
      return { icon: $r('app.media.hdy_app_twitch'), color: '#9146FF' };
    case 'pinterest':
      return { icon: $r('app.media.hdy_app_pinterest'), color: '#BD081C' };
    case 'patreon':
      return { icon: $r('app.media.hdy_app_patreon'), color: '#000000' };
    case 'medium':
      return { icon: $r('app.media.hdy_app_medium'), color: '#000000' };
    case 'tumblr':
      return { icon: $r('app.media.hdy_app_tumblr'), color: '#36465D' };
    case 'bluesky':
      return { icon: $r('app.media.hdy_app_bluesky'), color: '#1185FE' };
    case 'quora':
      return { icon: $r('app.media.hdy_app_quora'), color: '#B92B27' };
    case 'wikipedia':
    case '维基百科':
    case '維基百科':
      return { icon: $r('app.media.hdy_app_wikipedia'), color: '#000000' };
    case 'apple music':
      return { icon: $r('app.media.hdy_app_applemusic'), color: '#FA243C' };
    case 'apple tv':
      return { icon: $r('app.media.hdy_app_appletv'), color: '#000000' };
    case 'apple podcasts':
      return { icon: $r('app.media.hdy_app_applepodcasts'), color: '#9933CC' };
    case 'deezer':
      return { icon: $r('app.media.hdy_app_deezer'), color: '#A238FF' };
    case 'tidal':
      return { icon: $r('app.media.hdy_app_tidal'), color: '#000000' };
    case 'paypal':
    case '贝宝':
      return { icon: $r('app.media.hdy_app_paypal'), color: '#002991' };
    case 'ebay':
      return { icon: $r('app.media.hdy_app_ebay'), color: '#E53238' };
    case 'uber':
    case '优步':
      return { icon: $r('app.media.hdy_app_uber'), color: '#000000' };
    case 'airbnb':
    case '爱彼迎':
      return { icon: $r('app.media.hdy_app_airbnb'), color: '#FF5A5F' };
    case 'booking.com':
      return { icon: $r('app.media.hdy_app_bookingdotcom'), color: '#003A9A' };
    case 'trip.com':
      return { icon: $r('app.media.hdy_app_tripdotcom'), color: '#287DFA' };
    case 'strava':
      return { icon: $r('app.media.hdy_app_strava'), color: '#FC4C02' };
    case 'fitbit':
      return { icon: $r('app.media.hdy_app_fitbit'), color: '#00A5AE' }; // #00B0B9
    case 'duolingo':
    case '多邻国':
    case '多鄰國':
      return { icon: $r('app.media.hdy_app_duolingo'), color: '#49A902' }; // #58CC02
    case 'figma':
      return { icon: $r('app.media.hdy_app_figma'), color: '#F24E1E' };
    case 'trello':
      return { icon: $r('app.media.hdy_app_trello'), color: '#0052CC' };
    case 'evernote':
      return { icon: $r('app.media.hdy_app_evernote'), color: '#00A82D' };
    case 'deepl':
      return { icon: $r('app.media.hdy_app_deepl'), color: '#0F2B46' };
    case 'deepseek':
      return { icon: $r('app.media.hdy_app_deepseek'), color: '#5786FE' };
    case 'claude':
      return { icon: $r('app.media.hdy_app_claude'), color: '#D97757' };
    case 'perplexity':
      return { icon: $r('app.media.hdy_app_perplexity'), color: '#1CA3B6' }; // #1FB8CD
    case 'poe':
      return { icon: $r('app.media.hdy_app_poe'), color: '#5D5CDE' };
    case 'proton drive':
      return { icon: $r('app.media.hdy_app_protondrive'), color: '#EB508D' };
    case 'proton calendar':
      return { icon: $r('app.media.hdy_app_protoncalendar'), color: '#479DCF' }; // #50B0E9
    case 'v2ex':
      return { icon: $r('app.media.hdy_app_v2ex'), color: '#1F1F1F' };
    case 'roblox':
      return { icon: $r('app.media.hdy_app_roblox'), color: '#000000' };
    case 'crunchyroll':
      return { icon: $r('app.media.hdy_app_crunchyroll'), color: '#FF5E00' };
    case 'speedtest':
      return { icon: $r('app.media.hdy_app_speedtest'), color: '#141526' };
    case 'wireguard':
      return { icon: $r('app.media.hdy_app_wireguard'), color: '#88171A' };
    case 'tailscale':
      return { icon: $r('app.media.hdy_app_tailscale'), color: '#242424' };
    case 'tor browser':
      return { icon: $r('app.media.hdy_app_torbrowser'), color: '#7D4698' };
    case 'mullvad':
    case 'mullvad vpn':
      return { icon: $r('app.media.hdy_app_mullvad'), color: '#294D73' };
    case 'nordvpn':
      return { icon: $r('app.media.hdy_app_nordvpn'), color: '#4687FF' };
    case '1password':
      return { icon: $r('app.media.hdy_app_1password'), color: '#145FE4' };
    case 'naver':
      return { icon: $r('app.media.hdy_app_naver'), color: '#03AB4E' }; // #03C75A
    case 'gitee':
    case '码云':
      return { icon: $r('app.media.hdy_app_gitee'), color: '#C71D23' };
    case 'juejin':
    case '掘金':
    case '稀土掘金':
      return { icon: $r('app.media.hdy_app_juejin'), color: '#007FFF' };
    case 'csdn':
      return { icon: $r('app.media.hdy_app_csdn'), color: '#FC5531' };
    case 'feedly':
      return { icon: $r('app.media.hdy_app_feedly'), color: '#29AA49' }; // #2BB24C
    case 'gojek':
      return { icon: $r('app.media.hdy_app_gojek'), color: '#00AA13' };
    case 'grab':
      return { icon: $r('app.media.hdy_app_grab'), color: '#00AB4D' }; // #00B14F
    case 'todoist':
      return { icon: $r('app.media.hdy_app_todoist'), color: '#E44332' };
    case 'obsidian':
      return { icon: $r('app.media.hdy_app_obsidian'), color: '#7C3AED' };
    case 'logseq':
      return { icon: $r('app.media.hdy_app_logseq'), color: '#699E9E' }; // #85C8C8
    default:
      return undefined;
  }
}
