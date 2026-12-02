// Package httpapi exposes the todo store over HTTP.
package httpapi

import (
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"

	"github.com/go-chi/chi/v5"
	"github.com/go-chi/chi/v5/middleware"
	"github.com/prometheus/client_golang/prometheus"
	"github.com/prometheus/client_golang/prometheus/promhttp"

	"github.com/javier9609/ci-speed-lab/internal/todo"
)

type Server struct {
	store    *todo.Store
	log      *slog.Logger
	requests *prometheus.CounterVec
	registry *prometheus.Registry
}

func New(store *todo.Store, log *slog.Logger) *Server {
	reg := prometheus.NewRegistry()
	reqs := prometheus.NewCounterVec(prometheus.CounterOpts{
		Name: "todo_http_requests_total",
		Help: "HTTP requests by route and status.",
	}, []string{"route", "status"})
	reg.MustRegister(reqs)
	return &Server{store: store, log: log, requests: reqs, registry: reg}
}

func (s *Server) Routes() http.Handler {
	r := chi.NewRouter()
	r.Use(middleware.RequestID, middleware.Recoverer)
	r.Get("/healthz", func(w http.ResponseWriter, _ *http.Request) { w.WriteHeader(http.StatusNoContent) })
	r.Handle("/metrics", promhttp.HandlerFor(s.registry, promhttp.HandlerOpts{}))
	r.Route("/todos", func(r chi.Router) {
		r.Get("/", s.list)
		r.Post("/", s.create)
		r.Get("/{id}", s.get)
		r.Patch("/{id}", s.patch)
		r.Delete("/{id}", s.delete)
	})
	return r
}

func (s *Server) list(w http.ResponseWriter, _ *http.Request) {
	s.json(w, "list", http.StatusOK, s.store.List())
}

func (s *Server) create(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Title string `json:"title"`
	}
	if err := json.NewDecoder(r.Body).Decode(&in); err != nil {
		s.json(w, "create", http.StatusBadRequest, errBody(err))
		return
	}
	it, err := s.store.Create(in.Title)
	if err != nil {
		s.json(w, "create", http.StatusUnprocessableEntity, errBody(err))
		return
	}
	s.json(w, "create", http.StatusCreated, it)
}

func (s *Server) get(w http.ResponseWriter, r *http.Request) {
	it, err := s.store.Get(chi.URLParam(r, "id"))
	if err != nil {
		s.json(w, "get", statusFor(err), errBody(err))
		return
	}
	s.json(w, "get", http.StatusOK, it)
}

func (s *Server) patch(w http.ResponseWriter, r *http.Request) {
	var in struct {
		Done bool `json:"done"`
	}
	if err := json.NewDecoder(r.Body).Decode(&in); err != nil {
		s.json(w, "patch", http.StatusBadRequest, errBody(err))
		return
	}
	it, err := s.store.SetDone(chi.URLParam(r, "id"), in.Done)
	if err != nil {
		s.json(w, "patch", statusFor(err), errBody(err))
		return
	}
	s.json(w, "patch", http.StatusOK, it)
}

func (s *Server) delete(w http.ResponseWriter, r *http.Request) {
	if err := s.store.Delete(chi.URLParam(r, "id")); err != nil {
		s.json(w, "delete", statusFor(err), errBody(err))
		return
	}
	s.requests.WithLabelValues("delete", "204").Inc()
	w.WriteHeader(http.StatusNoContent)
}

func (s *Server) json(w http.ResponseWriter, route string, status int, v any) {
	s.requests.WithLabelValues(route, http.StatusText(status)).Inc()
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	if err := json.NewEncoder(w).Encode(v); err != nil {
		s.log.Error("encode response", "err", err)
	}
}

func statusFor(err error) int {
	if errors.Is(err, todo.ErrNotFound) {
		return http.StatusNotFound
	}
	return http.StatusInternalServerError
}

func errBody(err error) map[string]string { return map[string]string{"error": err.Error()} }
