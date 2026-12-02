package httpapi

import (
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"

	"github.com/javier9609/ci-speed-lab/internal/todo"
)

func newTestServer(t *testing.T) *httptest.Server {
	t.Helper()
	srv := httptest.NewServer(New(todo.NewStore(), slog.New(slog.NewTextHandler(io.Discard, nil))).Routes())
	t.Cleanup(srv.Close)
	return srv
}

func do(t *testing.T, method, url, body string) *http.Response {
	t.Helper()
	req, err := http.NewRequest(method, url, strings.NewReader(body))
	require.NoError(t, err)
	resp, err := http.DefaultClient.Do(req)
	require.NoError(t, err)
	t.Cleanup(func() { _ = resp.Body.Close() })
	return resp
}

func TestCRUD(t *testing.T) {
	srv := newTestServer(t)

	resp := do(t, http.MethodPost, srv.URL+"/todos", `{"title":"write spike"}`)
	require.Equal(t, http.StatusCreated, resp.StatusCode)
	var it todo.Item
	require.NoError(t, json.NewDecoder(resp.Body).Decode(&it))

	resp = do(t, http.MethodPatch, srv.URL+"/todos/"+it.ID, `{"done":true}`)
	require.Equal(t, http.StatusOK, resp.StatusCode)

	resp = do(t, http.MethodGet, srv.URL+"/todos", "")
	var items []todo.Item
	require.NoError(t, json.NewDecoder(resp.Body).Decode(&items))
	require.Len(t, items, 1)
	assert.True(t, items[0].Done)

	resp = do(t, http.MethodDelete, srv.URL+"/todos/"+it.ID, "")
	assert.Equal(t, http.StatusNoContent, resp.StatusCode)

	resp = do(t, http.MethodGet, srv.URL+"/todos/"+it.ID, "")
	assert.Equal(t, http.StatusNotFound, resp.StatusCode)
}

func TestValidation(t *testing.T) {
	srv := newTestServer(t)
	assert.Equal(t, http.StatusBadRequest, do(t, http.MethodPost, srv.URL+"/todos", `{`).StatusCode)
	assert.Equal(t, http.StatusUnprocessableEntity, do(t, http.MethodPost, srv.URL+"/todos", `{"title":" "}`).StatusCode)
}

func TestHealthAndMetrics(t *testing.T) {
	srv := newTestServer(t)
	assert.Equal(t, http.StatusNoContent, do(t, http.MethodGet, srv.URL+"/healthz", "").StatusCode)
	do(t, http.MethodGet, srv.URL+"/todos", "")
	resp := do(t, http.MethodGet, srv.URL+"/metrics", "")
	b, _ := io.ReadAll(resp.Body)
	assert.Contains(t, string(b), "todo_http_requests_total")
}
