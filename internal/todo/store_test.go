package todo

import (
	"fmt"
	"sync"
	"testing"

	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestCreateAndGet(t *testing.T) {
	s := NewStore()
	it, err := s.Create("  buy milk ")
	require.NoError(t, err)
	assert.Equal(t, "buy milk", it.Title)

	got, err := s.Get(it.ID)
	require.NoError(t, err)
	assert.Equal(t, it, got)
}

func TestCreateEmptyTitle(t *testing.T) {
	_, err := NewStore().Create("   ")
	assert.ErrorIs(t, err, ErrEmptyTitle)
}

func TestSetDoneAndDelete(t *testing.T) {
	s := NewStore()
	it, _ := s.Create("x")
	it, err := s.SetDone(it.ID, true)
	require.NoError(t, err)
	assert.True(t, it.Done)

	require.NoError(t, s.Delete(it.ID))
	_, err = s.Get(it.ID)
	assert.ErrorIs(t, err, ErrNotFound)
	assert.ErrorIs(t, s.Delete(it.ID), ErrNotFound)
}

func TestConcurrentCreates(t *testing.T) {
	s := NewStore()
	var wg sync.WaitGroup
	for i := 0; i < 200; i++ {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			_, err := s.Create(fmt.Sprintf("item-%d", i))
			assert.NoError(t, err)
		}(i)
	}
	wg.Wait()
	assert.Len(t, s.List(), 200)
}

func BenchmarkCreate(b *testing.B) {
	s := NewStore()
	for i := 0; i < b.N; i++ {
		_, _ = s.Create("bench")
	}
}
