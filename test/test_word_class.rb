# frozen_string_literal: true

require_relative 'test_helper'

# What w, iw, * and so on take for a word. Expected values were taken from
# NeoVim.
class TestWordClass < Test::Unit::TestCase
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

  def test_accented_letters_belong_to_the_word
    assert_edit 'été ab', 'dw', 'ab'
    assert_edit 'naïve x', 'de', ' x'
    assert_edit 'naïve x', "cwQ\e", 'Q x'
    assert_edit 'naïve x', '$dbx', ''
    assert_edit 'été_a b', 'dw', 'b'
    assert_edit 'été.ab', 'wx', 'étéab'
    assert_edit 'ab. été', '$bdge', 'abté'
    assert_edit 'straße x', 'dw', 'x'
    assert_edit 'Ωmega x', 'dw', 'x'
    assert_edit 'привет мир', 'dw', 'мир'
    assert_edit 'naïve x', 'gUw', 'NAÏVE x'
  end

  def test_japanese_is_divided_by_script
    assert_edit 'ひらカタ漢字', 'dw', 'カタ漢字'
    assert_edit '日本、。語', 'wdw', '日本語'
    assert_edit 'a　b', 'dw', 'b'
  end

  def test_search_word
    assert_edit 'a été b été', 'w*x', 'a été b té', [0, 10]
    assert_edit '日本の 日本人 日本を', '*x', '日本の 日本人 本を'
    assert_edit 'Rubyの aRuby Rubyを', '*x', 'Rubyの aRuby ubyを'
    assert_edit 'naïve x naïve', '$#x', 'aïve x naïve'
    assert_edit '  foo x foo', '*x', '  foo x oo'
  end

  def test_word_text_object
    assert_edit 'été b', 'diw', ' b'
    assert_edit 'a×b c', 'diw', ' c'
  end
end
