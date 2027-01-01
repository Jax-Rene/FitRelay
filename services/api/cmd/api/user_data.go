package main

import (
	"database/sql"
	"encoding/json"
	"errors"
	"net/http"
	"strings"
	"time"
	"unicode/utf8"
)

type coursePackPayload struct {
	ID           string           `json:"id"`
	Name         string           `json:"name"`
	Exercises    []map[string]any `json:"exercises"`
	CreatedAtMs  int64            `json:"created_at_ms"`
	UpdatedAtMs  int64            `json:"updated_at_ms"`
	LastUsedAtMs *int64           `json:"last_used_at_ms,omitempty"`
	UsageCount   int              `json:"usage_count"`
}

type exercisePresetPayload struct {
	ExerciseSlug string   `json:"exercise_slug"`
	LoadKG       *float64 `json:"load_kg,omitempty"`
	Sets         *int     `json:"sets,omitempty"`
	RestSeconds  *int     `json:"rest_seconds,omitempty"`
	UpdatedAtMs  int64    `json:"updated_at_ms"`
}

func (s *server) listCoursePacks(w http.ResponseWriter, r *http.Request) {
	ownerKey := ownerKeyFromContext(r)
	rows, err := s.db.QueryContext(
		r.Context(),
		`SELECT id, name, exercises_json, created_at_ms, updated_at_ms, last_used_at_ms, usage_count
		 FROM course_packs
		 WHERE owner_key=?
		 ORDER BY COALESCE(last_used_at_ms, updated_at_ms) DESC, updated_at_ms DESC`,
		ownerKey,
	)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法读取课程包。", "", true)
		return
	}
	defer rows.Close()

	packs := make([]coursePackPayload, 0)
	for rows.Next() {
		var pack coursePackPayload
		var exercisesJSON string
		var lastUsed sql.NullInt64
		if err := rows.Scan(
			&pack.ID,
			&pack.Name,
			&exercisesJSON,
			&pack.CreatedAtMs,
			&pack.UpdatedAtMs,
			&lastUsed,
			&pack.UsageCount,
		); err != nil {
			writeError(w, http.StatusInternalServerError, "storage_error", "无法解析课程包。", "", true)
			return
		}
		if lastUsed.Valid {
			v := lastUsed.Int64
			pack.LastUsedAtMs = &v
		}
		if err := json.Unmarshal([]byte(exercisesJSON), &pack.Exercises); err != nil || len(pack.Exercises) == 0 {
			continue
		}
		packs = append(packs, pack)
	}
	if err := rows.Err(); err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法读取课程包。", "", true)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"course_packs": packs})
}

func (s *server) upsertCoursePack(w http.ResponseWriter, r *http.Request) {
	ownerKey := ownerKeyFromContext(r)
	id := strings.TrimSpace(r.PathValue("id"))
	if id == "" || len(id) > 80 {
		writeError(w, http.StatusBadRequest, "invalid_course_pack", "课程包 ID 无效。", "", false)
		return
	}
	var req coursePackPayload
	if !decodeJSON(w, r, &req) {
		return
	}
	name := strings.TrimSpace(req.Name)
	nameRunes := utf8.RuneCountInString(name)
	if nameRunes == 0 || nameRunes > 60 {
		writeError(w, http.StatusUnprocessableEntity, "invalid_course_pack", "课程包名称需在 1 到 60 个字之间。", "", false)
		return
	}
	if len(req.Exercises) == 0 || len(req.Exercises) > 20 {
		writeError(w, http.StatusUnprocessableEntity, "invalid_course_pack", "课程包需包含 1 到 20 个动作。", "", false)
		return
	}
	exercisesBytes, err := json.Marshal(req.Exercises)
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid_course_pack", "课程包动作格式无效。", "", false)
		return
	}
	now := time.Now().UnixMilli()
	createdAt := req.CreatedAtMs
	if createdAt <= 0 {
		createdAt = now
	}
	updatedAt := req.UpdatedAtMs
	if updatedAt <= 0 {
		updatedAt = now
	}
	usageCount := req.UsageCount
	if usageCount < 0 {
		usageCount = 0
	}
	var lastUsed any
	if req.LastUsedAtMs != nil && *req.LastUsedAtMs > 0 {
		lastUsed = *req.LastUsedAtMs
	}

	_, err = s.db.ExecContext(
		r.Context(),
		`INSERT INTO course_packs(owner_key, id, name, exercises_json, created_at_ms, updated_at_ms, last_used_at_ms, usage_count)
		 VALUES(?,?,?,?,?,?,?,?)
		 ON CONFLICT(owner_key, id) DO UPDATE SET
		   name=excluded.name,
		   exercises_json=excluded.exercises_json,
		   updated_at_ms=excluded.updated_at_ms,
		   last_used_at_ms=COALESCE(excluded.last_used_at_ms, course_packs.last_used_at_ms),
		   usage_count=MAX(course_packs.usage_count, excluded.usage_count)`,
		ownerKey, id, name, string(exercisesBytes), createdAt, updatedAt, lastUsed, usageCount,
	)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法保存课程包。", "", true)
		return
	}
	pack, err := s.getCoursePack(r, ownerKey, id)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法读取已保存课程包。", "", true)
		return
	}
	s.enqueueCourseCover(ownerKey, pack)
	writeJSON(w, http.StatusOK, map[string]any{"course_pack": pack})
}

func (s *server) patchCoursePack(w http.ResponseWriter, r *http.Request) {
	ownerKey := ownerKeyFromContext(r)
	id := strings.TrimSpace(r.PathValue("id"))
	if id == "" || len(id) > 80 {
		writeError(w, http.StatusBadRequest, "invalid_course_pack", "课程包 ID 无效。", "", false)
		return
	}
	var req struct {
		Name      *string          `json:"name,omitempty"`
		Exercises []map[string]any `json:"exercises,omitempty"`
		RecordUse bool             `json:"record_use,omitempty"`
	}
	if !decodeJSON(w, r, &req) {
		return
	}
	existing, err := s.getCoursePack(r, ownerKey, id)
	if errors.Is(err, sql.ErrNoRows) {
		writeError(w, http.StatusNotFound, "course_pack_not_found", "课程包不存在。", "", false)
		return
	}
	if err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法读取课程包。", "", true)
		return
	}

	now := time.Now().UnixMilli()
	name := existing.Name
	exercises := existing.Exercises
	updatedAt := existing.UpdatedAtMs
	lastUsedAt := existing.LastUsedAtMs
	usageCount := existing.UsageCount

	if req.Name != nil {
		trimmed := strings.TrimSpace(*req.Name)
		n := utf8.RuneCountInString(trimmed)
		if n == 0 || n > 60 {
			writeError(w, http.StatusUnprocessableEntity, "invalid_course_pack", "课程包名称需在 1 到 60 个字之间。", "", false)
			return
		}
		name = trimmed
		updatedAt = now
	}
	if req.Exercises != nil {
		if len(req.Exercises) == 0 || len(req.Exercises) > 20 {
			writeError(w, http.StatusUnprocessableEntity, "invalid_course_pack", "课程包需包含 1 到 20 个动作。", "", false)
			return
		}
		exercises = req.Exercises
		updatedAt = now
	}
	if req.RecordUse {
		usageCount++
		v := now
		lastUsedAt = &v
	}

	exercisesBytes, err := json.Marshal(exercises)
	if err != nil {
		writeError(w, http.StatusBadRequest, "invalid_course_pack", "课程包动作格式无效。", "", false)
		return
	}
	var lastUsedVal any
	if lastUsedAt != nil && *lastUsedAt > 0 {
		lastUsedVal = *lastUsedAt
	}
	_, err = s.db.ExecContext(
		r.Context(),
		`UPDATE course_packs
		 SET name=?, exercises_json=?, updated_at_ms=?, last_used_at_ms=?, usage_count=?
		 WHERE owner_key=? AND id=?`,
		name, string(exercisesBytes), updatedAt, lastUsedVal, usageCount, ownerKey, id,
	)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法更新课程包。", "", true)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"course_pack": coursePackPayload{
			ID:           id,
			Name:         name,
			Exercises:    exercises,
			CreatedAtMs:  existing.CreatedAtMs,
			UpdatedAtMs:  updatedAt,
			LastUsedAtMs: lastUsedAt,
			UsageCount:   usageCount,
		},
	})
}

func (s *server) deleteCoursePack(w http.ResponseWriter, r *http.Request) {
	ownerKey := ownerKeyFromContext(r)
	id := strings.TrimSpace(r.PathValue("id"))
	if id == "" || len(id) > 80 {
		writeError(w, http.StatusBadRequest, "invalid_course_pack", "课程包 ID 无效。", "", false)
		return
	}
	if _, err := s.db.ExecContext(
		r.Context(),
		`DELETE FROM course_packs WHERE owner_key=? AND id=?`,
		ownerKey, id,
	); err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法删除课程包。", "", true)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"deleted": true, "id": id})
}

func (s *server) getCoursePack(r *http.Request, ownerKey, id string) (coursePackPayload, error) {
	var pack coursePackPayload
	var exercisesJSON string
	var lastUsed sql.NullInt64
	err := s.db.QueryRowContext(
		r.Context(),
		`SELECT id, name, exercises_json, created_at_ms, updated_at_ms, last_used_at_ms, usage_count
		 FROM course_packs
		 WHERE owner_key=? AND id=?`,
		ownerKey, id,
	).Scan(
		&pack.ID,
		&pack.Name,
		&exercisesJSON,
		&pack.CreatedAtMs,
		&pack.UpdatedAtMs,
		&lastUsed,
		&pack.UsageCount,
	)
	if err != nil {
		return coursePackPayload{}, err
	}
	if lastUsed.Valid {
		v := lastUsed.Int64
		pack.LastUsedAtMs = &v
	}
	if err := json.Unmarshal([]byte(exercisesJSON), &pack.Exercises); err != nil {
		return coursePackPayload{}, err
	}
	return pack, nil
}

func (s *server) listExercisePresets(w http.ResponseWriter, r *http.Request) {
	ownerKey := ownerKeyFromContext(r)
	rows, err := s.db.QueryContext(
		r.Context(),
		`SELECT exercise_slug, load_kg, sets, rest_seconds, updated_at_ms
		 FROM exercise_presets
		 WHERE owner_key=?`,
		ownerKey,
	)
	if err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法读取动作预设。", "", true)
		return
	}
	defer rows.Close()

	presets := make(map[string]exercisePresetPayload)
	for rows.Next() {
		var p exercisePresetPayload
		var load sql.NullFloat64
		var sets sql.NullInt64
		var rest sql.NullInt64
		if err := rows.Scan(&p.ExerciseSlug, &load, &sets, &rest, &p.UpdatedAtMs); err != nil {
			writeError(w, http.StatusInternalServerError, "storage_error", "无法解析动作预设。", "", true)
			return
		}
		if load.Valid {
			v := load.Float64
			p.LoadKG = &v
		}
		if sets.Valid {
			v := int(sets.Int64)
			p.Sets = &v
		}
		if rest.Valid {
			v := int(rest.Int64)
			p.RestSeconds = &v
		}
		if p.LoadKG != nil || p.Sets != nil || p.RestSeconds != nil {
			presets[p.ExerciseSlug] = p
		}
	}
	if err := rows.Err(); err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法读取动作预设。", "", true)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"exercise_presets": presets})
}

func (s *server) upsertExercisePreset(w http.ResponseWriter, r *http.Request) {
	ownerKey := ownerKeyFromContext(r)
	slug := strings.TrimSpace(r.PathValue("slug"))
	if slug == "" || len(slug) > 120 {
		writeError(w, http.StatusBadRequest, "invalid_exercise_preset", "动作标识无效。", "", false)
		return
	}
	var req struct {
		LoadKG           *float64 `json:"load_kg,omitempty"`
		Sets             *int     `json:"sets,omitempty"`
		RestSeconds      *int     `json:"rest_seconds,omitempty"`
		ClearLoadKG      bool     `json:"clear_load_kg,omitempty"`
		ClearSets        bool     `json:"clear_sets,omitempty"`
		ClearRestSeconds bool     `json:"clear_rest_seconds,omitempty"`
		UpdatedAtMs      int64    `json:"updated_at_ms,omitempty"`
	}
	if !decodeJSON(w, r, &req) {
		return
	}

	var existingLoad sql.NullFloat64
	var existingSets sql.NullInt64
	var existingRest sql.NullInt64
	err := s.db.QueryRowContext(
		r.Context(),
		`SELECT load_kg, sets, rest_seconds FROM exercise_presets WHERE owner_key=? AND exercise_slug=?`,
		ownerKey, slug,
	).Scan(&existingLoad, &existingSets, &existingRest)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法读取现有动作预设。", "", true)
		return
	}

	var nextLoad *float64
	if !req.ClearLoadKG {
		if req.LoadKG != nil {
			v := *req.LoadKG
			if v < 0 {
				v = 0
			}
			if v > 500 {
				v = 500
			}
			nextLoad = &v
		} else if existingLoad.Valid {
			v := existingLoad.Float64
			nextLoad = &v
		}
	}

	var nextSets *int
	if !req.ClearSets {
		if req.Sets != nil {
			v := *req.Sets
			if v < 1 {
				v = 1
			}
			if v > 8 {
				v = 8
			}
			nextSets = &v
		} else if existingSets.Valid {
			v := int(existingSets.Int64)
			nextSets = &v
		}
	}

	var nextRest *int
	if !req.ClearRestSeconds {
		if req.RestSeconds != nil {
			v := *req.RestSeconds
			if v < 0 {
				v = 0
			}
			if v > 600 {
				v = 600
			}
			nextRest = &v
		} else if existingRest.Valid {
			v := int(existingRest.Int64)
			nextRest = &v
		}
	}

	if nextLoad == nil && nextSets == nil && nextRest == nil {
		_, _ = s.db.ExecContext(
			r.Context(),
			`DELETE FROM exercise_presets WHERE owner_key=? AND exercise_slug=?`,
			ownerKey, slug,
		)
		writeJSON(w, http.StatusOK, map[string]any{"exercise_preset": nil})
		return
	}

	updatedAt := req.UpdatedAtMs
	if updatedAt <= 0 {
		updatedAt = time.Now().UnixMilli()
	}
	var loadVal any
	if nextLoad != nil {
		loadVal = *nextLoad
	}
	var setsVal any
	if nextSets != nil {
		setsVal = *nextSets
	}
	var restVal any
	if nextRest != nil {
		restVal = *nextRest
	}
	if _, err := s.db.ExecContext(
		r.Context(),
		`INSERT INTO exercise_presets(owner_key, exercise_slug, load_kg, sets, rest_seconds, updated_at_ms)
		 VALUES(?,?,?,?,?,?)
		 ON CONFLICT(owner_key, exercise_slug) DO UPDATE SET
		   load_kg=excluded.load_kg,
		   sets=excluded.sets,
		   rest_seconds=excluded.rest_seconds,
		   updated_at_ms=excluded.updated_at_ms`,
		ownerKey, slug, loadVal, setsVal, restVal, updatedAt,
	); err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法保存动作预设。", "", true)
		return
	}

	writeJSON(w, http.StatusOK, map[string]any{
		"exercise_preset": exercisePresetPayload{
			ExerciseSlug: slug,
			LoadKG:       nextLoad,
			Sets:         nextSets,
			RestSeconds:  nextRest,
			UpdatedAtMs:  updatedAt,
		},
	})
}

func (s *server) deleteExercisePreset(w http.ResponseWriter, r *http.Request) {
	ownerKey := ownerKeyFromContext(r)
	slug := strings.TrimSpace(r.PathValue("slug"))
	if slug == "" || len(slug) > 120 {
		writeError(w, http.StatusBadRequest, "invalid_exercise_preset", "动作标识无效。", "", false)
		return
	}
	if _, err := s.db.ExecContext(
		r.Context(),
		`DELETE FROM exercise_presets WHERE owner_key=? AND exercise_slug=?`,
		ownerKey, slug,
	); err != nil {
		writeError(w, http.StatusInternalServerError, "storage_error", "无法删除动作预设。", "", true)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"deleted": true, "exercise_slug": slug})
}
