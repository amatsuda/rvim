# frozen_string_literal: true

require_relative 'test_helper'

# Commands that look at single bytes of a line used to fail on non-ASCII text.
class TestNonAsciiText < Test::Unit::TestCase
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

  def test_completion
    assert_edit '日本 日本語', "A 日\x0E\e", '日本 日本語 日本'
    assert_edit 'Rubyは Ruby', "A Ru\x0E\e", 'Rubyは Ruby Ruby'
    assert_edit 'étage', "A ét\x0E\e", 'étage étage'
  end

  def test_sentences
    assert_edit 'été ici. Là bas. x', ')x', 'été ici. à bas. x', [0, 11]
    assert_edit 'été ici. Là bas. x', 'dis', ' Là bas. x'
    assert_edit 'été ici. Là bas. x', 'wdas', 'Là bas. x'
  end

  def test_abbreviations
    assert_edit 'été', ":iab foo bar\rA foo \e", 'été bar '
    assert_edit 'été', ":iab foo bar\rAéfoo \e", 'étééfoo '
    assert_edit 'x', ":iab é bar\rA é \e", 'x bar '
  end

  def test_linebreak_keeps_characters_whole
    editor = Rvim::Editor.new(Reline.core.config)
    editor.settings.set(:linebreak, true)
    screen = Rvim::Screen.allocate
    screen.instance_variable_set(:@editor, editor)
    assert_equal [[0, '日本語 '], [10, 'のテキスト '], [26, 'です ね']], screen.send(:split_line_segments, '日本語 のテキスト です ね', 12)
  end
end
