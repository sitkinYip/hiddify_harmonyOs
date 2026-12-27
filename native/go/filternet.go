package main

import (
	"context"
	"errors"
	"regexp"
	"sync"
	"time"

	"github.com/v7lthronyx1/filternet/pkg/filternet"
)

type reportProgress struct {
	Stage   string `json:"stage"`
	Percent int    `json:"percent"`
	HTML    string `json:"html,omitempty"`
}

type reportRun struct {
	id       string
	progress reportProgress
	cancel   context.CancelFunc
}

type reportQueue struct {
	sync.Mutex
	current *reportRun
}

var reportRegion = regexp.MustCompile(`^[a-z0-9_-]{1,16}$`)
var networkReports reportQueue

type reportRunner func(context.Context, filternet.Options) (*filternet.Report, error)

// Report data never crosses the VPN event bus. The initiating page owns its
// handle. Delayed cancellation from an old page cannot stop a later job.
func (q *reportQueue) start(id, region, dir string, runner reportRunner) bool {
	if len(id) != 36 || !reportRegion.MatchString(region) {
		return false
	}
	q.Lock()
	defer q.Unlock()
	if q.current != nil {
		return false
	}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Minute)
	job := &reportRun{id: id, progress: reportProgress{Stage: "region"}, cancel: cancel}
	q.current = job
	go func() {
		defer cancel()
		completed := false
		defer func() {
			if recover() != nil || !completed {
				q.publish(job, reportProgress{Stage: "failed"})
			}
		}()
		options := filternet.Options{Lang: "en", Region: region, CacheDir: dir, RedactIP: true,
			OnProgress: func(p filternet.Progress) {
				switch p.Stage {
				case "region", "probes", "speedtest", "analyze":
					q.publish(job, reportProgress{Stage: p.Stage, Percent: max(0, min(p.Percent, 99))})
				}
			},
		}
		doc, err := runner(ctx, options)
		if err != nil || doc == nil || ctx.Err() != nil {
			return
		}
		html, err := filternet.RenderHTMLBytes(doc)
		if err != nil || len(html) == 0 || len(html) > 8<<20 || ctx.Err() != nil {
			return
		}
		q.publish(job, reportProgress{Stage: "done", Percent: 100, HTML: string(html)})
		completed = true
	}()
	return true
}

func (q *reportQueue) publish(job *reportRun, next reportProgress) {
	q.Lock()
	defer q.Unlock()
	if q.current == job {
		job.progress = next
	}
}

func (q *reportQueue) take(id string, stop bool) (reportProgress, error) {
	q.Lock()
	defer q.Unlock()
	job := q.current
	if job == nil || job.id != id {
		return reportProgress{}, errors.New("report unavailable")
	}
	if stop || job.progress.Stage == "done" || job.progress.Stage == "failed" {
		q.current = nil
		job.cancel()
	}
	if stop {
		return reportProgress{Stage: "cancelled"}, nil
	}
	return job.progress, nil
}
