package importer_test

import (
	"context"
	"database/sql"
	"path/filepath"
	"testing"

	"github.com/google/uuid"
	"github.com/stretchr/testify/require"
	"github.com/tradermemos/api/internal/db"
	"github.com/tradermemos/api/internal/importer"
	"github.com/tradermemos/api/internal/store"
)

// Round-trip CSV rows (MetaTrader sync) may carry per-position MAE/MFE. A new
// import stores them on the trade's journal; re-sending the same rows with
// excursion fills it in on the already-imported trade, without touching notes.
func TestCommitRoundTripExcursion(t *testing.T) {
	conn, err := db.Open(filepath.Join(t.TempDir(), "t.db"))
	require.NoError(t, err)
	require.NoError(t, db.Migrate(conn))
	q := store.New(conn)
	ctx := context.Background()

	u, err := q.CreateUser(ctx, store.CreateUserParams{ID: uuid.New().String(), Email: "x@x.com", PasswordHash: "x"})
	require.NoError(t, err)
	acc, err := q.CreateAccount(ctx, store.CreateAccountParams{
		ID: uuid.New().String(), UserID: u.ID, Name: "MT5", BaseCurrency: "USD",
	})
	require.NoError(t, err)

	mapping := map[string]string{
		"symbol": "symbol", "side": "side", "quantity": "quantity",
		"open_time": "open_time", "open_price": "open_price",
		"close_time": "close_time", "close_price": "close_price",
		"multiplier": "multiplier", "instrument_type": "instrument_type",
		"mae": "mae", "mfe": "mfe", "setup": "setup",
	}
	setupName := func(tradeID string) string {
		j, err := q.GetTradeJournal(ctx, store.GetTradeJournalParams{TradeID: tradeID, UserID: u.ID})
		if err != nil || !j.SetupID.Valid {
			return ""
		}
		st, err := q.GetSetup(ctx, store.GetSetupParams{ID: j.SetupID.String, UserID: u.ID})
		require.NoError(t, err)
		return st.Name
	}
	robot := ""
	row := func(mae, mfe string) []map[string]string {
		return []map[string]string{{
			"symbol": "XAUUSDm", "side": "sell", "quantity": "0.01",
			"open_time": "2026.12.18 00:41:01", "open_price": "3688.11",
			"close_time": "2026.12.18 00:42:21", "close_price": "3687.92",
			"multiplier": "100", "instrument_type": "forex", "mae": mae, "mfe": mfe,
			"setup": robot,
		}}
	}
	journalFor := func() store.TradeJournal {
		trades, err := q.ListTrades(ctx, store.ListTradesParams{UserID: u.ID})
		require.NoError(t, err)
		require.Len(t, trades, 1)
		j, err := q.GetTradeJournal(ctx, store.GetTradeJournalParams{TradeID: trades[0].ID, UserID: u.ID})
		require.NoError(t, err)
		return j
	}

	// 1) First import without excursion: no journal values.
	parsed := importer.NewGeneric(mapping).WithSourceTZ("UTC").ParseRows(row("", ""))
	require.Empty(t, parsed.Errors)
	res, err := importer.Commit(ctx, q, u.ID, acc.ID, sql.NullString{}, parsed)
	require.NoError(t, err)
	require.Equal(t, 2, res.Inserted)
	trades, err := q.ListTrades(ctx, store.ListTradesParams{UserID: u.ID})
	require.NoError(t, err)
	require.Len(t, trades, 1)
	_, err = q.GetTradeJournal(ctx, store.GetTradeJournalParams{TradeID: trades[0].ID, UserID: u.ID})
	require.ErrorIs(t, err, sql.ErrNoRows)

	// A note written by the user must survive the excursion backfill.
	require.NoError(t, q.UpsertTradeJournal(ctx, store.UpsertTradeJournalParams{
		TradeID: trades[0].ID, UserID: u.ID, Notes: "nota do usuario",
	}))

	// 2) Re-send with excursion and robot: fills are duplicates, MAE/MFE and
	// the robot (setup) land on the trade.
	robot = "Mavrik Scalper"
	parsed = importer.NewGeneric(mapping).WithSourceTZ("UTC").ParseRows(row("1.23", "-0.40"))
	res, err = importer.Commit(ctx, q, u.ID, acc.ID, sql.NullString{}, parsed)
	require.NoError(t, err)
	require.Equal(t, 0, res.Inserted)
	require.Equal(t, 2, res.Skipped)
	require.Equal(t, 1, res.Annotated)
	j := journalFor()
	require.True(t, j.Mae.Valid)
	require.InDelta(t, 1.23, j.Mae.Float64, 1e-9)
	require.InDelta(t, 0.40, j.Mfe.Float64, 1e-9) // magnitude
	require.Equal(t, "nota do usuario", j.Notes)
	require.Equal(t, "Mavrik Scalper", setupName(trades[0].ID))

	// A setup the user picked survives a later re-sync naming another robot.
	robot = "Outro Robo"
	parsed = importer.NewGeneric(mapping).WithSourceTZ("UTC").ParseRows(row("1.23", "0.40"))
	_, err = importer.Commit(ctx, q, u.ID, acc.ID, sql.NullString{}, parsed)
	require.NoError(t, err)
	require.Equal(t, "Mavrik Scalper", setupName(trades[0].ID))
	robot = "Manual"

	// 3) A fresh trade imported with excursion gets it on first insert.
	rows := row("2.5", "0.7")
	rows[0]["open_time"] = "2026.12.18 01:00:00"
	rows[0]["close_time"] = "2026.12.18 01:05:00"
	parsed = importer.NewGeneric(mapping).WithSourceTZ("UTC").ParseRows(rows)
	res, err = importer.Commit(ctx, q, u.ID, acc.ID, sql.NullString{}, parsed)
	require.NoError(t, err)
	require.Equal(t, 2, res.Inserted)
	require.Equal(t, 1, res.Annotated)
	trades, err = q.ListTrades(ctx, store.ListTradesParams{UserID: u.ID})
	require.NoError(t, err)
	require.Len(t, trades, 2)
	found := false
	for _, tr := range trades {
		jj, err := q.GetTradeJournal(ctx, store.GetTradeJournalParams{TradeID: tr.ID, UserID: u.ID})
		if err == nil && jj.Mae.Valid && jj.Mae.Float64 == 2.5 {
			found = true
			require.InDelta(t, 0.7, jj.Mfe.Float64, 1e-9)
			require.Equal(t, "Manual", setupName(tr.ID))
		}
	}
	require.True(t, found, "new trade should carry its MAE")
}
