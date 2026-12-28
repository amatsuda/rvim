# frozen_string_literal: true

require_relative 'test_helper'

# Counts on text objects. Expected values were taken from NeoVim.
class TestTextObjectCount < Test::Unit::TestCase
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

  WORDS = 'ab cd ef gh'
  PARAGRAPHS = 'ab|cd||ef|gh||ij|kl'
  NESTED = '((ab) cd) ef'

  def test_inner_words
    assert_edit WORDS, 'd2iw', 'cd ef gh'
    assert_edit WORDS, 'd3iw', ' ef gh'
    assert_edit WORDS, '2d2iw', 'ef gh'
    assert_edit 'ab.cd ef', 'd2iw', 'cd ef'
    assert_edit 'ab.cd ef', 'd2iW', 'ef'
    assert_edit 'ab cd|ef gh', 'wd2iw', 'ab  gh', [0, 3]
  end

  def test_words
    assert_edit WORDS, 'd2aw', 'ef gh'
    assert_edit WORDS, 'wwd2aw', 'ab cd', [0, 4]
    assert_edit 'ab  cd ef', 'lld2aw', 'ab'
    assert_edit 'あい うえ お', 'd2aw', 'お'
    assert_edit '  ab', 'wdaw', '  '
  end

  def test_too_many
    assert_edit WORDS, 'd9iw', WORDS
    assert_edit WORDS, '$d2aw', WORDS
    assert_edit NESTED, 'fbd3i(', NESTED
  end

  def test_other_operators_and_dot
    assert_edit WORDS, "c2iwX\e", 'Xcd ef gh'
    assert_edit WORDS, 'y2iwP', "ab #{WORDS}"
    assert_edit WORDS, 'gU3iw', 'AB CD ef gh'
    assert_edit WORDS, 'diw3.', 'ef gh'
    assert_edit "#{WORDS} ij", 'daw2.', 'gh ij'
    assert_edit WORDS, 'd2iwu', WORDS
  end

  def test_brackets
    assert_edit NESTED, 'fbd2i(', '() ef'
    assert_edit NESTED, 'fbd2a(', ' ef'
    assert_edit '<a><b>x</b></a>', 'fxd2it', '<a></a>'
  end

  def test_quotes_are_included
    assert_edit 'a "b c" d', 'fbd2i"', 'a  d'
  end

  def test_paragraphs_and_sentences
    assert_edit PARAGRAPHS, 'd2ip', 'ef|gh||ij|kl'
    assert_edit PARAGRAPHS, 'd2ap', 'ij|kl'
    assert_edit 'aa. bb. cc. dd', 'd2is', 'bb. cc. dd'
    assert_edit 'aa. bb. cc. dd', 'd2as', 'cc. dd'
  end

  def test_visual
    assert_edit WORDS, 'v2iwd', 'cd ef gh'
    assert_edit WORDS, 'viw2iwd', ' ef gh'
    assert_edit 'ab|cd', 'viwiwd', ''
    assert_edit NESTED, 'fbv2i(d', '() ef'
    assert_edit NESTED, 'fbvi(i(d', '() ef'
    assert_edit PARAGRAPHS, 'vipipd', 'ef|gh||ij|kl'
  end

  def test_line_boundaries
    assert_edit 'ab||cd ef', 'd2iw', 'cd ef'
    assert_edit 'ab||cd', "jciwX\e", 'ab|X|cd'
    assert_edit 'ab||cd', 'jdiw', 'ab||cd'
  end
end
