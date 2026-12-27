# frozen_string_literal: true

require_relative 'test_helper'

# iw / aw looked at single bytes and raised on multibyte text. Expected
# values were taken from NeoVim.
class TestTextobjWordMultibyte < Test::Unit::TestCase
  def assert_edit(line, keys, expected)
    editor = Rvim::Editor.new(Reline.core.config)
    editor.settings.set(:clipboard, '')
    editor.instance_variable_set(:@buffer_of_lines, [+line])
    editor.config.editing_mode = :vi_command
    keys.each_char do |ch|
      sym = editor.send(:synthesize_key, ch).method_symbol
      editor.update(Reline::Key.new(ch, sym, false))
    end
    assert_equal [expected], editor.buffer_of_lines, keys
  end

  def test_japanese_words
    assert_edit 'あい うえ お', 'diw', ' うえ お'
    assert_edit 'あい うえ お', 'ldiw', ' うえ お'
    assert_edit 'あい うえ お', 'daw', 'うえ お'
    assert_edit 'あい うえ お', 'viwd', ' うえ お'
    assert_edit 'x あい', 'wdaw', 'x'
  end

  def test_words_end_where_the_script_changes
    assert_edit '漢字カタカナーひらがな', 'diw', 'カタカナーひらがな'
    assert_edit '漢字カタカナーひらがな', 'lldiw', '漢字ひらがな'
    assert_edit '漢字かな x', "ciwX\e", 'Xかな x'
    assert_edit '漢字、かな', 'lldiw', '漢字かな'
    assert_edit 'a、b c', 'diW', ' c'
  end

  def test_accented_letters_are_word_characters
    assert_edit 'café x', 'diw', ' x'
  end
end
