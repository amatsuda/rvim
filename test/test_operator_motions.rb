# frozen_string_literal: true

require_relative 'test_helper'

# Operator + motion semantics checked against vim.
class TestOperatorMotions < Test::Unit::TestCase
  def setup
    @editor = Rvim::Editor.new(Reline.core.config)
    @editor.open(nil)
    @editor.config.editing_mode = :vi_command
    @editor.settings.set(:shiftwidth, 2)
    @editor.settings.set(:expandtab, true)
  end

  def run_keys(keys, lines, line: 0, col: 0)
    @editor.instance_variable_set(:@buffer_of_lines, lines.map { |l| +l })
    @editor.instance_variable_set(:@line_index, line)
    @editor.instance_variable_set(:@byte_pointer, col)
    keys.each_char { |ch| @editor.feed_key(ch) }
    @editor.buffer_of_lines
  end

  # -- backward motions are exclusive of the cursor ----------------------

  def test_dh_keeps_cursor_char
    assert_equal ['ac'], run_keys('dh', ['abc'], col: 2)
  end

  def test_db_keeps_cursor_char
    assert_equal ['bar'], run_keys('db', ['foo bar'], col: 4)
  end

  def test_d0_keeps_cursor_char
    assert_equal ['c'], run_keys('d0', ['abc'], col: 2)
  end

  def test_dF_and_dT_are_exclusive
    assert_equal ['for'], run_keys('dFo', ['foo bar'], col: 6)
    assert_equal ['foor'], run_keys('dTo', ['foo bar'], col: 6)
  end

  def test_backward_over_multibyte
    assert_equal ['あう'], run_keys('dh', ['あいう'], col: 6)
  end

  # -- motions needing a second key ----------------------------------------

  def test_dt_and_df
    assert_equal ['f()'], run_keys('dt)', ['f(abc)'], col: 2)
    assert_equal ['b,c'], run_keys('df,', ['a,b,c'])
  end

  def test_dt_with_missing_char_cancels
    assert_equal ["abc"], run_keys("dtz", ["abc"])
  end

  def test_dgg
    assert_equal %w[c], run_keys('dgg', %w[a b c], line: 1)
  end

  def test_d_mark_linewise
    assert_equal %w[c], run_keys("majd'a", %w[a b c])
  end

  def test_dot_repeats_dt
    assert_equal [")x)"], run_keys("dt).", ["ab)cd)x)"])
  end

  # -- operators that aren't motions --------------------------------------

  def test_unbound_key_cancels_operator
    assert_equal ['a,b'], run_keys('d&', ['a,b'])
  end

  # -- cw / cW ----------------------------------------------------------------

  def test_cw_changes_to_end_of_word
    assert_equal ['X bar'], run_keys("cwX\e", ['foo bar'])
  end

  def test_c2w
    assert_equal ['X c'], run_keys("c2wX\e", ['a b c'])
  end

  def test_cw_on_last_char_of_word
    assert_equal ['foX bar'], run_keys("cwX\e", ['foo bar'], col: 2)
  end

  def test_cW
    assert_equal ['X c'], run_keys("cWX\e", ['a.b c'])
  end

  def test_cw_on_punctuation_run
    assert_equal ['fooX'], run_keys("cwX\e", ['foo.,'], col: 3)
  end

  # -- paragraph motions: exclusive-linewise ------------------------------

  def test_d_close_brace_keeps_separator
    assert_equal ['', 'c'], run_keys('d}', ['a', 'b', '', 'c'])
  end

  def test_close_brace_skips_blank_run
    run_keys("}", ["", "", "a", "", "b"])
    assert_equal 3, @editor.line_index
  end

  def test_d_close_brace_at_end_of_buffer_takes_last_char
    assert_equal [''], run_keys('d}', ['abc'])
  end

  def test_failed_vertical_motion_cancels_operator
    assert_equal %w[a b], run_keys('dj', %w[a b], line: 1)
    assert_equal %w[a b], run_keys('dk', %w[a b])
    assert_equal %w[a b], run_keys('>j', %w[a b], line: 1)
  end

  # -- shift operators ------------------------------------------------------

  def test_shift_with_motions
    assert_equal ['  a', '  b', 'c'], run_keys('>j', %w[a b c])
    assert_equal ['  a', '  b'], run_keys('>G', %w[a b])
    assert_equal %w[a b], run_keys('<j', ['  a', '  b'])
  end

  def test_shift_text_object
    assert_equal ['  a', '  b', '', 'c'], run_keys('>ip', ['a', 'b', '', 'c'])
  end

  def test_shift_doubled_with_count_and_dot
    assert_equal ['  a', '  b', '  c', 'd'], run_keys('3>>', %w[a b c d])
    assert_equal ['    a'], run_keys('>>.', ['a'])
  end
end
