# frozen_string_literal: true

require_relative 'test_helper'

# . repeats the last change, even one that left the text as it was.
class TestRepeatWithoutEffect < Test::Unit::TestCase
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

  def test_changes_nothing_changed_by
    assert_edit 'ab|cd', 'xrbj.', 'b|bd'
    assert_edit 'AB|cd', 'xgUUj.', 'B|CD'
    assert_edit 'ab|cd', "xcwb\ej.", 'b|b'
    assert_edit 'ab|cd', "xi\ej.", 'b|cd'
  end

  def test_commands_that_failed_or_were_cancelled
    assert_edit 'ab|cd', 'xdfzj.', 'b|d'
    assert_edit 'ab|cd', "xr\ej.", 'b|d'
    assert_edit 'ab|cd', 'x9rbj.', 'b|d'
    assert_edit 'ab|cd', "xc\ej.", 'b|d'
  end

  def test_yanks
    assert_edit 'ab|cd', 'xyyj.', 'b|d'
  end
end
