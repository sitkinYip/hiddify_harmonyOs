// The domain probes below only exercise local matchers. The IP is a
// documentation address, so GeoIP cannot hide a missing domain match.
package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/sagernet/sing-box/adapter"
	"github.com/sagernet/sing-box/common/srs"
	rules "github.com/sagernet/sing-box/route/rule"
	M "github.com/sagernet/sing/common/metadata"
)

var cnSamples = strings.Fields(`
	www.qq.com www.jd.com www.taobao.com www.bilibili.com www.huawei.com
	www.zhihu.com www.baidu.com www.sina.com.cn www.163.com www.mi.com
	www.tmall.com www.douyin.com www.ixigua.com www.xiaohongshu.com www.douban.com
	www.meituan.com www.pinduoduo.com www.youku.com www.iqiyi.com www.sohu.com
	www.weibo.com www.sogou.com www.dianping.com www.csdn.net www.jianshu.com
	www.cnblogs.com www.ximalaya.com www.ctrip.com www.amap.com www.toutiao.com
	www.alipay.com www.bankofchina.com www.cmbchina.com www.icbc.com.cn www.10086.cn
	www.189.cn www.12306.cn www.gov.cn www.360.cn www.aliyun.com
	www.huaweicloud.com www.tencent.com cloud.tencent.com www.alibabacloud.com www.bytedance.com
	www.deepseek.com www.kimi.com www.doubao.com www.bing.com.cn www.zhipin.com
	www.ithome.com www.bangumi.tv music.163.com wx.qq.com open.weixin.qq.com
	api.bilibili.com i0.hdslb.com g.alicdn.com img10.360buyimg.com res.wx.qq.com
	static.zhihu.com api.vc.bilibili.com vd.l.qq.com search.jd.com cloud.huawei.com
	developer.huawei.com developer.harmonyos.com developer.huaweicloud.com www.harmonyos.com repo.huaweicloud.com
	mirrors.tuna.tsinghua.edu.cn registry.npmmirror.com www.douyu.com www.kuaishou.com www.yhd.com
	www.vip.com www.feishu.cn www.kugou.com www.123pan.com pan.baidu.com
	www.wps.cn www.lanzou.com www.vivo.com www.oppo.com www.speedtest.cn
	www.oschina.net gitee.com gitcode.com
`)
var outsideSamples = strings.Fields(`
	www.google.com www.google.co.jp www.googleapis.com www.youtube.com i.ytimg.com
	www.gstatic.com accounts.google.com www.facebook.com www.instagram.com www.whatsapp.com
	www.tiktok.com www.twitter.com x.com t.me telegram.org
	www.github.com github.com raw.githubusercontent.com objects.githubusercontent.com gitlab.com
	www.wikipedia.org en.wikipedia.org www.reddit.com cdn.jsdelivr.net www.openai.com
	api.openai.com chatgpt.com anthropic.com claude.ai www.netflix.com
	www.spotify.com www.amazon.com www.amazon.co.jp www.cloudflare.com cp.cloudflare.com
	cloudflare-dns.com dns.google dns.quad9.net one.one.one.one www.duckduckgo.com
	duckduckgo.com www.bbc.com news.ycombinator.com www.nytimes.com www.dropbox.com
	www.paypal.com www.ebay.com example.com www.gitlab.com www.gitbook.com
	www.hiddify.com hiddify.com signal.org www.disneyplus.com www.twitch.tv
	www.patreon.com discord.com www.pinterest.com www.quora.com www.notion.so
	www.figma.com www.linkedin.com stackoverflow.com www.vimeo.com www.freebsd.org
	www.debian.org pkg.go.dev golang.org go.dev proxy.golang.org
	registry.npmjs.org hub.docker.com www.mozilla.org www.apple.com www.microsoft.com
	www.bing.com login.microsoftonline.com www.office.com store.steampowered.com www.cloudflare.net
	www.telegram.org developer.apple.com api.github.com addons.mozilla.org youtube.com
	qq.com.example.org notqq.com taobao.com.google.com github.com.myexample.org
`)
var adSamples = strings.Fields(`
	ad.qq.com ads.google.com ad.doubleclick.net googleads.g.doubleclick.net pagead2.googlesyndication.com
	www.googleadservices.com www.googletagmanager.com www.google-analytics.com ads.facebook.com ads.twitter.com
	marketing.jd.com tmeadcomm.y.qq.com e.qq.com ad.mi.com nsclick.baidu.com
	cpro.baidu.com union.baidu.com mobads.baidu.com ads.youtube.com ads.yahoo.com
`)

type geoMatcher []adapter.HeadlessRule

func (list geoMatcher) matches(meta adapter.InboundContext) bool {
	for _, r := range list {
		meta.ResetRuleCache()
		if r.Match(&meta) {
			return true
		}
	}
	return false
}

// Decode directly with upstream sing-box as an independent reference.
// Recover text only from the pinned comparison files for corpus generation.
func referenceSet(root, name string, recoverNames bool) (geoMatcher, []string, error) {
	data, err := os.ReadFile(filepath.Join(root, name))
	if err != nil {
		return nil, nil, err
	}
	set, err := srs.Read(bytes.NewReader(data), recoverNames)
	if err != nil {
		return nil, nil, err
	}
	var matcher geoMatcher
	var probes []string
	for _, row := range set.Options.Rules {
		opt := row.DefaultOptions
		if recoverNames {
			probes = append(probes, opt.Domain...)
			for _, suffix := range opt.DomainSuffix {
				if !strings.HasPrefix(suffix, ".") {
					probes = append(probes, suffix)
				}
				probes = append(probes, "www."+strings.TrimPrefix(suffix, "."))
			}
			// Prefer the original binary trie over a reconstructed one.
			row.DefaultOptions.Domain, row.DefaultOptions.DomainSuffix = nil, nil
		}
		item, err := rules.NewHeadlessRule(context.Background(), row)
		if err != nil {
			return nil, nil, err
		}
		matcher = append(matcher, item)
	}
	slices.Sort(probes)
	return matcher, slices.Compact(probes), nil
}

func domainProbe(host string) adapter.InboundContext {
	return adapter.InboundContext{Inbound: "vpn", Network: "tcp", Domain: host, Destination: M.ParseSocksaddr("192.0.2.1:443"), IPVersion: 4}
}

func testGeoCoverage(profile, dir, endpoint string) error {
	root := filepath.Join(dir, "rules")
	base, _, err := referenceSet(root, "geosite-cn.srs", false)
	if err != nil {
		return err
	}
	extra, _, err := referenceSet(root, "geosite-cn-extra.srs", false)
	if err != nil {
		return err
	}
	block, _, err := referenceSet(root, "geosite-ads.srs", false)
	if err != nil {
		return err
	}
	adExtra, adHosts, err := referenceSet(root, "geosite-ads-extra.srs", true)
	if err != nil {
		return err
	}
	cfg, _ := json.Marshal(fields{"testUrl": endpoint + "/generate_204", "dns": endpoint + "/remote", "directDns": endpoint + "/domestic",
		"splitDns": true, "cnDirect": true, "blockAds": true})
	s, code := openWithSettings(1, profile, "local", dir, string(cfg))
	if code != ok {
		return fmt.Errorf("geo coverage startup code %d", code)
	}
	defer s.close()
	router := s.proxies.router
	var prevented, checked int
	for _, host := range adHosts {
		meta := domainProbe(host)
		if !adExtra.matches(meta) {
			continue
		}
		checked++
		if !block.matches(meta) && !base.matches(meta) && extra.matches(meta) {
			prevented++
		}
		if routeDecision(router, meta) != "reject" {
			return fmt.Errorf("built-in ad rule did not block %s before CN routing", host)
		}
	}
	fmt.Fprintf(output, "SagerNet ad samples checked=%d overlap with extra direct=%d\n", checked, prevented)
	if checked != 1671 || prevented != 224 {
		return fmt.Errorf("unexpected ad coverage")
	}
	for _, tc := range []struct {
		label                string
		hosts                []string
		old, direct, blocked int
	}{
		{"common CN", cnSamples, 42, 86, 0},
		{"outside controls", outsideSamples, 1, 1, 0},
		{"advertising controls", adSamples, 0, 1, 17},
	} {
		var before, after, blocked, previouslyBlocked int
		for _, host := range tc.hosts {
			meta := domainProbe(host)
			want := ""
			switch {
			case host == "www.gstatic.com" || host == "cp.cloudflare.com":
				want = selectedTag
			case block.matches(meta):
				previouslyBlocked++
				want = "reject"
			case adExtra.matches(meta):
				want = "reject"
			case base.matches(meta):
				before++
				want = directTag
			case extra.matches(meta):
				want = directTag
			}
			got := routeDecision(router, meta)
			if want != got {
				return fmt.Errorf("domain %s route %q expected %q", host, got, want)
			}
			if got == directTag {
				after++
			}
			if got == "reject" {
				blocked++
			}
		}
		fmt.Fprintf(output, "%s n=%d original direct=%d final direct=%d original blocked=%d final blocked=%d\n", tc.label, len(tc.hosts), before, after, previouslyBlocked, blocked)
		if before != tc.old || after != tc.direct || blocked != tc.blocked {
			return fmt.Errorf("unexpected coverage for %s", tc.label)
		}
	}
	if root := os.Getenv("HIDDIFY_TEST_COMPARE_RULES"); root != "" {
		return compareOutsideRules(root, router, base, extra, block)
	}
	return nil
}

func compareOutsideRules(root string, router adapter.Router, base, extra, block geoMatcher) error {
	other, _, err := referenceSet(root, "MetaCubeX-sing-cn.srs", false)
	if err != nil {
		return err
	}
	for _, name := range []string{"geosite-geolocation-!cn.srs", "MetaCubeX-sing-geolocation-!cn.srs"} {
		ref, inputs, err := referenceSet(root, name, true)
		if err != nil {
			return err
		}
		var picked, existing, sager, metaCube, leaked int
		for _, domain := range inputs {
			meta := domainProbe(domain)
			if !ref.matches(meta) || block.matches(meta) {
				continue
			}
			picked++
			if base.matches(meta) {
				existing++
				continue
			}
			if extra.matches(meta) {
				sager++
			}
			if other.matches(meta) {
				metaCube++
			}
			if routeDecision(router, meta) == directTag {
				leaked++
			}
		}
		fmt.Fprintf(output, "%s generated=%d matched after ad filtering=%d existing=%d added SagerNet=%d MetaCubeX=%d after exceptions=%d\n",
			name, len(inputs), picked, existing, sager, metaCube, leaked)
		if len(inputs) < 40000 || sager == 0 || leaked != 0 {
			return fmt.Errorf("overseas conflicts in %s", name)
		}
	}
	return nil
}
