package ui

import (
	"math"

	"fyne.io/fyne/v2"
	"fyne.io/fyne/v2/canvas"
	"fyne.io/fyne/v2/theme"
	"fyne.io/fyne/v2/widget"
)

// passwordStrength returns a 0..1 score and a coarse label for pw, from a
// charset-entropy estimate with a repetition penalty. Advisory display only —
// it gates nothing; the unlock password's real protection is the Argon2id KDF.
func passwordStrength(pw string) (float64, string) {
	if pw == "" {
		return 0, ""
	}

	var lower, upper, digit, other bool
	unique := make(map[rune]struct{})
	n := 0
	for _, r := range pw {
		n++
		unique[r] = struct{}{}
		switch {
		case r >= 'a' && r <= 'z':
			lower = true
		case r >= 'A' && r <= 'Z':
			upper = true
		case r >= '0' && r <= '9':
			digit = true
		default:
			other = true
		}
	}

	charset := 0
	if lower {
		charset += 26
	}
	if upper {
		charset += 26
	}
	if digit {
		charset += 10
	}
	if other {
		charset += 33
	}

	// Repeated characters carry less entropy than length suggests; average
	// the length with the unique-character count so "aaaaaaaa" scores low.
	effective := (float64(n) + float64(len(unique))) / 2
	bits := effective * math.Log2(float64(charset))

	return strengthFromBits(bits)
}

// strengthMeter is a thin, color-coded strength readout: a rounded track whose
// fill width follows the score and whose color steps from red through amber to
// green, with a small caption naming the level. It replaces widget.ProgressBar
// for strength display — the progress bar's full-height primary-colored fill
// read as a prominent button, not a meter.
type strengthMeter struct {
	widget.BaseWidget
	score float64
	label string
}

func newStrengthMeter() *strengthMeter {
	m := &strengthMeter{}
	m.ExtendBaseWidget(m)
	return m
}

// SetStrength updates the meter from a 0..1 score and its label. An empty
// label with a zero score (the empty-password case) collapses the fill and
// caption without hiding the track. Main thread only.
func (m *strengthMeter) SetStrength(score float64, label string) {
	m.score = math.Min(math.Max(score, 0), 1)
	m.label = label
	m.Refresh()
}

const (
	meterBarHeight   float32 = 6
	meterBarMinWidth float32 = 80
)

// meterWidestLabel sizes the caption slot so the bar does not resize as the
// label changes while typing.
const meterWidestLabel = "Very weak"

func (m *strengthMeter) CreateRenderer() fyne.WidgetRenderer {
	track := canvas.NewRectangle(theme.Color(theme.ColorNameInputBackground))
	track.CornerRadius = meterBarHeight / 2
	fill := canvas.NewRectangle(theme.Color(theme.ColorNameSuccess))
	fill.CornerRadius = meterBarHeight / 2
	if m.score <= 0 {
		fill.Hide()
	}
	caption := canvas.NewText("", theme.Color(theme.ColorNamePlaceHolder))
	caption.TextSize = theme.Size(theme.SizeNameCaptionText)
	return &strengthMeterRenderer{meter: m, track: track, fill: fill, caption: caption}
}

type strengthMeterRenderer struct {
	meter   *strengthMeter
	track   *canvas.Rectangle
	fill    *canvas.Rectangle
	caption *canvas.Text
}

// captionSlot is the fixed width reserved for the caption (widest label at the
// caption text size), so the bar length is stable while the label changes.
func (r *strengthMeterRenderer) captionSlot() fyne.Size {
	return fyne.MeasureText(meterWidestLabel, r.caption.TextSize, fyne.TextStyle{})
}

func (r *strengthMeterRenderer) MinSize() fyne.Size {
	slot := r.captionSlot()
	h := float32(math.Max(float64(slot.Height), float64(meterBarHeight)))
	return fyne.NewSize(meterBarMinWidth+theme.Padding()+slot.Width, h)
}

func (r *strengthMeterRenderer) Layout(size fyne.Size) {
	slot := r.captionSlot()
	barWidth := size.Width - slot.Width - theme.Padding()
	if barWidth < 0 {
		barWidth = 0
	}
	barY := (size.Height - meterBarHeight) / 2

	r.track.Move(fyne.NewPos(0, barY))
	r.track.Resize(fyne.NewSize(barWidth, meterBarHeight))
	r.fill.Move(fyne.NewPos(0, barY))
	r.fill.Resize(fyne.NewSize(barWidth*float32(r.meter.score), meterBarHeight))

	capSize := r.caption.MinSize()
	r.caption.Move(fyne.NewPos(barWidth+theme.Padding(), (size.Height-capSize.Height)/2))
	r.caption.Resize(capSize)
}

func (r *strengthMeterRenderer) Refresh() {
	r.track.FillColor = theme.Color(theme.ColorNameInputBackground)
	// A zero-width rounded rectangle still paints its corner arcs as a dot, so
	// the fill is hidden outright while there is nothing to show.
	r.fill.Hidden = r.meter.score <= 0
	switch {
	case r.meter.score >= 0.75:
		r.fill.FillColor = theme.Color(theme.ColorNameSuccess)
	case r.meter.score >= 0.45:
		r.fill.FillColor = theme.Color(theme.ColorNameWarning)
	default:
		r.fill.FillColor = theme.Color(theme.ColorNameError)
	}
	r.caption.Text = r.meter.label
	r.caption.Color = theme.Color(theme.ColorNamePlaceHolder)
	r.caption.TextSize = theme.Size(theme.SizeNameCaptionText)
	r.Layout(r.meter.Size())
	canvas.Refresh(r.meter)
}

func (r *strengthMeterRenderer) Objects() []fyne.CanvasObject {
	return []fyne.CanvasObject{r.track, r.fill, r.caption}
}

func (r *strengthMeterRenderer) Destroy() {}

// strengthFromBits maps an entropy estimate (bits) to a 0..1 bar score and a
// coarse label, the shared scale used by both the typed-password heuristic and
// the generator's entropy-accurate readout.
func strengthFromBits(bits float64) (float64, string) {
	label := "Very weak"
	switch {
	case bits >= 80:
		label = "Strong"
	case bits >= 60:
		label = "Good"
	case bits >= 36:
		label = "Fair"
	case bits >= 28:
		label = "Weak"
	}
	return math.Min(bits/80, 1), label
}
