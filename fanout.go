// fanout.go — CSV jobs fanned out to a worker pool, with a single
// dedicated writer goroutine collecting the summaries.
//
//   go run fanout.go -jobs jobs.csv -out summary.txt -workers 4
//
// The shape of it:
//
//   main ──► jobs chan ──► worker 1 ─┐
//                │          worker 2 ─┼──► results chan ──► writer ──► summary.txt
//                │          worker 3 ─┘        (one writer only, so no
//                └─────────── ... ─────────────  mutex is needed on the file)
//
// Coordination, in order:
//   1. main reads the CSV, sends every job into the jobs channel, closes it.
//   2. each worker ranges over jobs until the channel closes, then calls wg.Done.
//   3. main waits for all workers, then closes the results channel.
//   4. the writer ranges over results until that channel closes, then exits.
//   5. main waits for the writer and prints a total.
//
// A channel is only ever closed by its sender, and only once — that is what
// makes the two range loops terminate cleanly.
package main

import (
	"encoding/csv"
	"flag"
	"fmt"
	"log"
	"os"
	"strconv"
	"sync"
	"time"
)

// Job is one row of the CSV file.
type Job struct {
	ID         string
	Name       string
	DurationMs int // simulated work time, in milliseconds
}

// Summary is what a worker reports when a job finishes. It is the only
// thing that crosses from workers to the writer.
type Summary struct {
	ID         string
	Name       string
	Worker     int
	StartedAt  time.Time
	FinishedAt time.Time
	Err        error
}

// readJobs parses the CSV. The header must be: id,name,duration_ms.
// Rows with a bad duration are skipped with a warning, not fatal.
func readJobs(path string) ([]Job, error) {
	f, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer f.Close()

	r := csv.NewReader(f)
	r.FieldsPerRecord = 3
	records, err := r.ReadAll()
	if err != nil {
		return nil, err
	}

	var jobs []Job
	for i, rec := range records {
		if i == 0 {
			continue // header
		}
		ms, err := strconv.Atoi(rec[2])
		if err != nil || ms < 0 {
			log.Printf("warning: skipping row %d (%v): bad duration %q", i+1, rec, rec[2])
			continue
		}
		jobs = append(jobs, Job{ID: rec[0], Name: rec[1], DurationMs: ms})
	}
	return jobs, nil
}

// worker runs jobs until the jobs channel is closed, reporting a Summary
// for each one on the results channel.
func worker(id int, jobs <-chan Job, results chan<- Summary, wg *sync.WaitGroup) {
	defer wg.Done()
	for job := range jobs {
		start := time.Now()
		// Real work would go here: call an API, process a file, run a
		// command, etc. We just sleep for the job's simulated duration.
		time.Sleep(time.Duration(job.DurationMs) * time.Millisecond)
		results <- Summary{
			ID:         job.ID,
			Name:       job.Name,
			Worker:     id,
			StartedAt:  start,
			FinishedAt: time.Now(),
		}
	}
}

// writer is the ONLY goroutine that touches the output file. It ranges over
// results until the channel is closed, then signals completion on done.
func writer(results <-chan Summary, outPath string, done chan<- int) {
	f, err := os.Create(outPath)
	if err != nil {
		log.Fatalf("cannot create %s: %v", outPath, err)
	}
	defer f.Close()

	n := 0
	for s := range results {
		fmt.Fprintf(f, "%s | %-18s | worker %d | started %s | took %s\n",
			s.ID, s.Name, s.Worker,
			s.StartedAt.Format("15:04:05.000"),
			s.FinishedAt.Sub(s.StartedAt).Round(time.Millisecond))
		n++
	}
	done <- n // tell main how many summaries were written
}

func main() {
	jobsPath := flag.String("jobs", "jobs.csv", "CSV file with id,name,duration_ms rows")
	outPath := flag.String("out", "summary.txt", "summary file to write")
	workers := flag.Int("workers", 4, "number of worker goroutines")
	flag.Parse()

	jobs, err := readJobs(*jobsPath)
	if err != nil {
		log.Fatalf("cannot read jobs: %v", err)
	}
	if len(jobs) == 0 {
		log.Fatalf("no usable jobs in %s", *jobsPath)
	}

	start := time.Now()
	jobsCh := make(chan Job)
	resultsCh := make(chan Summary, len(jobs)) // buffered: workers never block on the writer

	var wg sync.WaitGroup
	for w := 1; w <= *workers; w++ {
		wg.Add(1)
		go worker(w, jobsCh, resultsCh, &wg)
	}

	done := make(chan int)
	go writer(resultsCh, *outPath, done)

	for _, job := range jobs {
		jobsCh <- job
	}
	close(jobsCh) // no more jobs: workers drain the channel and exit

	wg.Wait()          // all workers finished
	close(resultsCh)   // no more summaries: writer drains and exits
	n := <-done        // how many lines the writer wrote

	fmt.Printf("%d jobs, %d workers, %d summaries written to %s in %s\n",
		len(jobs), *workers, n, *outPath, time.Since(start).Round(time.Millisecond))
}
