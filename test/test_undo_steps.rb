# frozen_string_literal: true

require_relative 'test_helper'

# What one `u` takes back. Expected values were taken from NeoVim.
class TestUndoSteps < Test::Unit::TestCase
  def setup
    @editor = Rvim::Editor.new(Reline.core.config)
    @editor.settings.set(:clipboard, '')
  end

  def assert_edit(text, keys, expected)
    lines = text.split('|')
    @editor.instance_variable_set(:@buffer_of_lines, lines.map { |l| +l })
    @editor.instance_variable_set(:@line_index, 0)
    @editor.instance_variable_set(:@byte_pointer, 0)
    @editor.instance_variable_set(:@undo_redo_history, [[lines.map { |l| +l }, 0, 0]])
    @editor.instance_variable_set(:@undo_redo_index, 0)
    @editor.config.editing_mode = :vi_command
    keys.each_char do |ch|
      sym = @editor.send(:synthesize_key, ch).method_symbol
      @editor.update(Reline::Key.new(ch, sym, false))
    end
    assert_equal expected, @editor.buffer_of_lines.join('|'), keys
  end

  def test_insert_includes_the_change_that_started_it
    %W[ohi\eu Ohi\eu 3ohi\eu cwX\eu ciwX\eu CX\eu ccX\eu SX\eu sX\eu vlcX\eu Vjcx\eu].each do |keys|
      assert_edit 'abc def|gh|i', keys, 'abc def|gh|i'
    end
    assert_edit 'xy|z', "ohi\eu\x12", 'xy|hi|z'
    assert_edit 'xy|z', "ohi\eoyo\eu", 'xy|hi|z'
    assert_edit 'xy', "xihi\eu", 'y'
  end

  def test_change_without_typing
    assert_edit 'abcd', "cw\eu", 'abcd'
    assert_edit 'abcd', "vlc\eu", 'abcd'
  end

  def test_insert_longer_than_the_history
    assert_edit 'xy', "i#{'a' * 250}\eu", 'xy'
  end

  def test_dot
    assert_edit 'abcdefgh', 'x.u', 'bcdefgh'
    assert_edit 'abcdefgh', 'x.uu', 'abcdefgh'
    assert_edit 'abcdefgh', "x.u\x12", 'cdefgh'
    assert_edit 'abcdefgh', 'vld2.u', 'cdefgh'
    assert_edit 'a|b|c|d', 'dd.u', 'b|c|d'
    assert_edit 'xy', "ihi\e3.u", 'hixy'
    assert_edit 'a|b', "ohi\e.u", 'a|hi|b'
  end

  def test_macro
    assert_edit 'abcdef', 'qqxq@qu', 'bcdef'
    assert_edit 'abcdef', 'qqxq@quu', 'abcdef'
    assert_edit 'abcdef', 'qqxq2@qu', 'bcdef'
    assert_edit 'abcdef', 'qqxlxq@qu', 'bdef'
  end
end
