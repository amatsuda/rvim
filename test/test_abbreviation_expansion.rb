# frozen_string_literal: true

require_relative 'test_helper'

# Abbreviations while typing. Expected values were taken from NeoVim.
class TestAbbreviationExpansion < Test::Unit::TestCase
  def assert_edit(text, keys, expected, cursor = nil)
    lines = text.split('|')
    editor = Rvim::Editor.new(Reline.core.config)
    editor.settings.set(:clipboard, '')
    editor.instance_variable_set(:@buffer_of_lines, lines.map { |l| +l })
    editor.instance_variable_set(:@undo_redo_history, [[lines.map { |l| +l }, 0, 0]])
    editor.instance_variable_set(:@undo_redo_index, 0)
    editor.config.editing_mode = :vi_command
    keys.each_char do |ch|
      sym = editor.send(:synthesize_key, ch).method_symbol
      editor.update(Reline::Key.new(ch, sym, false))
    end
    assert_equal expected, editor.buffer_of_lines.join('|'), keys
    assert_equal cursor, [editor.line_index, editor.byte_pointer], keys if cursor
  end

  def assert_insert(text, keys, expected, cursor = nil)
    assert_edit text, ":iab foo bar\r#{keys}", expected, cursor
  end

  def test_cursor_stays_behind_the_expansion
    assert_insert 'x yz', "wifoo q\e", 'x bar qyz', [0, 6]
    assert_insert 'x yz', "wifoo)q\e", 'x bar)qyz', [0, 6]
    assert_edit 'x yz', ":iab foo été\rwifoo q\e", 'x été qyz', [0, 8]
  end

  def test_escape_and_enter_expand
    assert_insert 'x yz', "A foo\e", 'x yz bar', [0, 7]
    assert_insert 'x yz', "wifoo\rq\e", 'x bar|qyz', [1, 0]
  end

  def test_only_typed_text_expands
    assert_insert 'foo yz', "ea q\e", 'foo q yz'
    assert_insert 'x fo', "Ao \e", 'x foo '
    assert_insert 'x yz', "Afoo \e", 'x yzbar '
  end

  def test_after_other_commands
    assert_insert 'x yz', "ofoo\e", 'x yz|bar'
    assert_insert 'x yz', "ccfoo \e", 'bar '
    assert_insert 'x yz', "wvcfoo \e", 'x bar z'
  end

  def test_undo_count_and_dot
    assert_insert 'x yz', "wifoo\eu", 'x yz'
    assert_insert 'x yz', "w3ifoo \e", 'x bar bar bar yz'
    assert_insert 'x yz', "wC foo\e.", 'x  ba bar'
  end

  def test_short_command_names
    %w[ab abb ia iab iabbrev norea noreab inorea inoreabb].each do |name|
      assert_edit 'x', ":#{name} foo bar\rA foo\e", 'x bar'
    end
    assert_edit 'x', ":iab foo bar\r:iunab foo\rA foo\e", 'x foo'
  end

  def test_command_line
    assert_edit 'ab|cb', ":cab S s/b/X/\r:S\r", 'aX|cb'
    assert_edit 'ab|cb', ":cab S s/b/X/\r:S\ex", 'b|cb'
    assert_edit 'ab S', ":cab S Q\r/S\r", 'ab S', [0, 3]
  end
end
