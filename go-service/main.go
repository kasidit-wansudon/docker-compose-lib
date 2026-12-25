// A small service to start from: notes are kept in MySQL, and the list is
// cached in Redis.
package main

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/go-sql-driver/mysql"
	"github.com/redis/go-redis/v9"
)

type app struct {
	db    *sql.DB
	cache *redis.Client
}

const cacheKey = "notes"

func main() {
	if len(os.Args) > 1 && os.Args[1] == "healthcheck" {
		os.Exit(healthcheck())
	}
	if err := run(); err != nil {
		slog.Error("stopped", "error", err)
		os.Exit(1)
	}
}

func listenAddr() string {
	if a := os.Getenv("LISTEN_ADDR"); a != "" {
		return a
	}
	return ":8080"
}

func run() error {
	c := mysql.NewConfig()
	c.Net, c.Addr = "tcp", os.Getenv("DB_ADDR")
	c.DBName, c.User, c.Passwd = os.Getenv("DB_DATABASE"), os.Getenv("DB_USERNAME"), os.Getenv("DB_PASSWORD")
	c.ParseTime = true
	c.Timeout, c.ReadTimeout, c.WriteTimeout = 3*time.Second, 5*time.Second, 5*time.Second
	connector, err := mysql.NewConnector(c)
	if err != nil {
		return err
	}
	a := &app{
		db: sql.OpenDB(connector),
		// A cache that hangs must not hold up a request for long.
		cache: redis.NewClient(&redis.Options{
			Addr: os.Getenv("REDIS_ADDR"), Password: os.Getenv("REDIS_PASSWORD"),
			DialTimeout: time.Second, ReadTimeout: 500 * time.Millisecond, MaxRetries: -1,
		}),
	}
	defer a.db.Close()
	defer a.cache.Close()
	a.db.SetMaxOpenConns(10)
	a.db.SetConnMaxLifetime(3 * time.Minute)

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	_, err = a.db.ExecContext(ctx, `CREATE TABLE IF NOT EXISTS notes (
		id BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY, text VARCHAR(500) NOT NULL)`)
	if err != nil {
		return err
	}

	mux := http.NewServeMux()
	mux.HandleFunc("GET /healthz", a.health)
	mux.HandleFunc("GET /notes", a.list)
	mux.HandleFunc("POST /notes", a.add)
	srv := &http.Server{Addr: listenAddr(), Handler: mux, ReadTimeout: 10 * time.Second}
	failed := make(chan error, 1)
	go func() { failed <- srv.ListenAndServe() }()
	slog.Info("listening", "addr", srv.Addr)
	select {
	case err := <-failed:
		return err
	case <-ctx.Done():
	}
	// "docker compose stop" waits 10 seconds before it kills.
	end, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	return srv.Shutdown(end)
}

func (a *app) health(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(r.Context(), 2*time.Second)
	defer cancel()
	status, parts := http.StatusOK, map[string]string{"mysql": "ok", "redis": "ok"}
	if err := a.db.PingContext(ctx); err != nil {
		slog.Error("mysql", "error", err)
		status, parts["mysql"] = http.StatusServiceUnavailable, "down"
	}
	// The service works without its cache, only slower.
	if err := a.cache.Ping(ctx).Err(); err != nil {
		slog.Warn("redis", "error", err)
		parts["redis"] = "down"
	}
	reply(w, status, parts)
}

func (a *app) list(w http.ResponseWriter, r *http.Request) {
	if data, err := a.cache.Get(r.Context(), cacheKey).Bytes(); err == nil {
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("X-Cache", "hit")
		_, _ = w.Write(data)
		return
	}
	rows, err := a.db.QueryContext(r.Context(), "SELECT text FROM notes ORDER BY id DESC LIMIT 100")
	if err != nil {
		fail(w, err)
		return
	}
	defer rows.Close()
	notes := []string{}
	for rows.Next() {
		var n string
		if err := rows.Scan(&n); err != nil {
			fail(w, err)
			return
		}
		notes = append(notes, n)
	}
	if err := rows.Err(); err != nil {
		fail(w, err)
		return
	}
	data, _ := json.Marshal(notes)
	if err := a.cache.Set(r.Context(), cacheKey, data, time.Minute).Err(); err != nil {
		slog.Warn("redis", "error", err)
	}
	reply(w, http.StatusOK, notes)
}

func (a *app) add(w http.ResponseWriter, r *http.Request) {
	var in struct{ Text string }
	err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4<<10)).Decode(&in)
	if err != nil || in.Text == "" || len([]rune(in.Text)) > 500 {
		reply(w, http.StatusBadRequest, map[string]string{"error": "text must have 1 to 500 characters"})
		return
	}
	if _, err := a.db.ExecContext(r.Context(), "INSERT INTO notes (text) VALUES (?)", in.Text); err != nil {
		fail(w, err)
		return
	}
	// Also when the visitor has gone. A list that is being read right now can
	// still put back the old one, for a minute at most.
	if err := a.cache.Del(context.WithoutCancel(r.Context()), cacheKey).Err(); err != nil {
		slog.Warn("redis", "error", err)
	}
	reply(w, http.StatusCreated, in)
}

func fail(w http.ResponseWriter, err error) {
	slog.Error("request failed", "error", err)
	reply(w, http.StatusInternalServerError, map[string]string{"error": "internal error"})
}

func reply(w http.ResponseWriter, status int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(v)
}

// healthcheck is what Docker runs inside the container.
func healthcheck() int {
	client := http.Client{Timeout: 3 * time.Second}
	addr := listenAddr()
	if addr[0] == ':' {
		addr = "127.0.0.1" + addr
	}
	res, err := client.Get("http://" + addr + "/healthz")
	if err == nil {
		defer res.Body.Close()
		if res.StatusCode == http.StatusOK {
			return 0
		}
		err = errors.New(res.Status)
	}
	slog.Error("unhealthy", "error", err)
	return 1
}
