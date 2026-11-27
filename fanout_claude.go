// fanout.go — CSV jobs fanned out to a worker pool, with a single
// dedicated writer goroutine collecting the summaries.
//
//	go run fanout.go -jobs jobs.csv -out summary.txt -workers 4
//
//	producer ──► jobs ──► worker 1..N ──► results ──► writer ──► summary.txt
//	    ▲                     ▲                          │
//	    └──── ctx (SIGINT/SIGTERM, or writer I/O error) ─┘
//
// Ownership / close rules:
//   - producer owns jobs: streams the CSV, closes jobs when done or cancelled.
//   - workers share results: main closes it after wg.Wait().
//   - writer always drains results to completion, even after a write error,
//     so a worker can never block forever on send.
//   - cancellation stops the producer and short-circuits in-flight jobs;
//     every job that was handed out still produces exactly one Summary.
package main

import (
	"bufio"
	"context"
	"encoding/csv"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"os"
	"os/signal"
	"slices"
	"strconv"
	"sync"
	"syscall"
	"time"
)

var wantHeader = []string{"id", "name", "duration_ms"}

type Job struct {
	ID         string
	Name       string
	DurationMs int
}

type Summary struct {
	Job
	Worker     int
	StartedAt  time.Time
	FinishedAt time.Time
	Err        error
}

type produceResult struct {
	sent, skipped int
	err           error
}

type writeResult struct {
	written, failed int
	err             error
}

// produce streams jobs from r into jobs. Bad rows are skipped with a warning;
// a malformed header or CSV syntax error is fatal. Cancellation is not an
// error here — main reports context.Cause separately.
func produce(ctx context.Context, r io.Reader, jobs chan<- Job) (res produceResult) {
	cr := csv.NewReader(r)
	cr.FieldsPerRecord = -1 // check arity ourselves so one short row isn't fatal
	cr.TrimLeadingSpace = true

	hdr, err := cr.Read()
	if err != nil {
		res.err = fmt.Errorf("reading header: %w", err)
		return
	}
	if !slices.Equal(hdr, wantHeader) {
		res.err = fmt.Errorf("header is %q, want %q", hdr, wantHeader)
		return
	}

	for {
		rec, err := cr.Read()
		if err == io.EOF {
			return
		}
		if err != nil {
			res.err = err // *csv.ParseError carries the line number
			return
		}
		line, _ := cr.FieldPos(0) // real source line, correct across quoted newlines

		if len(rec) != 3 {
			log.Printf("warning: line %d: want 3 fields, got %d; skipping", line, len(rec))
			res.skipped++
			continue
		}
		ms, err := strconv.Atoi(rec[2])
		if err != nil || ms < 0 {
			log.Printf("warning: line %d: bad duration %q; skipping", line, rec[2])
			res.skipped++
			continue
		}

		select {
		case jobs <- Job{ID: rec[0], Name: rec[1], DurationMs: ms}:
			res.sent++
		case <-ctx.Done():
			return
		}
	}
}

// run does the actual work for one job. Replace the body with real work;
// keep it ctx-aware so Ctrl-C doesn't have to wait out long jobs.
func run(ctx context.Context, job Job) error {
	if ctx.Err() != nil {
		return context.Cause(ctx)
	}
	t := time.NewTimer(time.Duration(job.DurationMs) * time.Millisecond)
	defer t.Stop()
	select {
	case <-t.C:
		return nil
	case <-ctx.Done():
		return context.Cause(ctx)
	}
}

func worker(ctx context.Context, id int, jobs <-chan Job, results chan<- Summary) {
	for job := range jobs {
		s := Summary{Job: job, Worker: id, StartedAt: time.Now()}
		s.Err = run(ctx, job)
		s.FinishedAt = time.Now()
		results <- s // never blocks indefinitely: writer always drains
	}
}

// writer is the only goroutine touching out. On a write error it cancels the
// pipeline but keeps draining results so workers can finish.
func writer(out io.Writer, results <-chan Summary, cancel context.CancelCauseFunc) (res writeResult) {
	bw := bufio.NewWriter(out)
	for s := range results {
		if s.Err != nil {
			res.failed++
		}
		if res.err != nil {
			continue // drain only
		}
		status := "ok"
		if s.Err != nil {
			status = "error: " + s.Err.Error()
		}
		_, err := fmt.Fprintf(bw, "%s | %-18s | worker %d | started %s | took %s | %s\n",
			s.ID, s.Name, s.Worker,
			s.StartedAt.Format("15:04:05.000"),
			s.FinishedAt.Sub(s.StartedAt).Round(time.Millisecond),
			status)
		if err != nil {
			res.err = fmt.Errorf("writing summary: %w", err)
			cancel(res.err)
			continue
		}
		res.written++
	}
	if res.err == nil {
		if err := bw.Flush(); err != nil {
			res.err = fmt.Errorf("flushing summary: %w", err)
		}
	}
	return
}

func runPipeline() error {
	jobsPath := flag.String("jobs", "jobs.csv", "CSV file with id,name,duration_ms rows")
	outPath := flag.String("out", "summary.txt", "summary file to write")
	workers := flag.Int("workers", 4, "number of worker goroutines (>=1)")
	flag.Parse()

	if *workers < 1 {
		return fmt.Errorf("-workers must be >= 1, got %d", *workers)
	}

	// Open both files up front: fail before any work is done, not halfway.
	in, err := os.Open(*jobsPath)
	if err != nil {
		return err
	}
	defer in.Close()

	out, err := os.Create(*outPath)
	if err != nil {
		return err
	}
	defer out.Close() // backstop; the checked Close is below

	sigCtx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	ctx, cancel := context.WithCancelCause(sigCtx)
	defer cancel(nil)

	start := time.Now()
	jobsCh := make(chan Job)
	resultsCh := make(chan Summary, *workers) // small slack; writer is concurrent

	prodDone := make(chan produceResult, 1)
	go func() {
		defer close(jobsCh)
		prodDone <- produce(ctx, in, jobsCh)
	}()

	var wg sync.WaitGroup
	wg.Add(*workers)
	for i := 1; i <= *workers; i++ {
		go func() {
			defer wg.Done()
			worker(ctx, i, jobsCh, resultsCh)
		}()
	}

	writeDone := make(chan writeResult, 1)
	go func() { writeDone <- writer(out, resultsCh, cancel) }()

	wg.Wait()
	close(resultsCh)
	w := <-writeDone
	p := <-prodDone

	err = errors.Join(p.err, w.err, out.Close())
	if err == nil && ctx.Err() != nil {
		err = fmt.Errorf("interrupted: %w", context.Cause(ctx))
	}
	if err == nil && p.sent == 0 {
		err = fmt.Errorf("no usable jobs in %s", *jobsPath)
	}

	fmt.Printf("%d jobs (%d skipped, %d failed), %d workers, %d summaries written to %s in %s\n",
		p.sent, p.skipped, w.failed, *workers, w.written, *outPath,
		time.Since(start).Round(time.Millisecond))

	if err == nil && w.failed > 0 {
		err = fmt.Errorf("%d job(s) failed", w.failed)
	}
	return err
}

func main() {
	log.SetFlags(0)
	if err := runPipeline(); err != nil {
		log.Fatal(err) // only after all defers in runPipeline have run
	}
}
