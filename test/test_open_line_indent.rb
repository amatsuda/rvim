# frozen_string_literal: true

require_relative 'test_helper'

# Expected values were taken from NeoVim.
class TestOpenLineIndent < Test::Unit::TestCase
  def setup
    @editor = Rvim::Editor.new(Reline.core.config)
    @editor.settings.set(:clipboard, '')
    @editor.settings.set(:expandtab, true)
    @editor.settings.set(:shiftwidth, 2)
    @editor.settings.set(:autoindent, true)
  end

  def assert_edit(text, keys, expected, cursor = nil)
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
    assert_equal cursor, [@editor.line_index, @editor.byte_pointer], keys if cursor
  end

  def test_open_line_keeps_the_indent
    assert_edit '  a|z', "ob\e", '  a|  b|z', [1, 2]
    assert_edit '  a|z', "Ob\e", '  b|  a|z', [0, 2]
    assert_edit "\ta|z", "ob\e", "\ta|        b|z"
    @editor.settings.set(:expandtab, false)
    assert_edit "\ta|z", "ob\e", "\ta|\tb|z"
    assert_edit '          a|z', "ob\e", "          a|\t  b|z"
    @editor.settings.set(:expandtab, true)
    assert_edit '  a|z', "ob\eu", '  a|z'
  end

  def test_open_line_with_a_count_or_dot
    assert_edit '  a|z', "2ob\rc\e", '  a|  b|  c|  b|  c|z', [4, 2]
    assert_edit '  a|z', "ob\e2.", '  a|  b|  b|  b|z', [3, 2]
  end

  def test_no_indent_without_the_options_or_with_paste
    @editor.settings.set(:paste, true)
    assert_edit '  a|z', "ob\e", '  a|b|z'
    @editor.settings.set(:paste, false)
    @editor.settings.set(:autoindent, false)
    assert_edit '  a|z', "ob\e", '  a|b|z'
  end

  def test_unused_indent_is_removed
    assert_edit '  a|z', "o\e", '  a||z', [1, 0]
    assert_edit '  a|z', "3o\e", '  a||||z'
    assert_edit '  a|z', "o\rb\e", '  a||  b|z'
    assert_edit '  a|z', "A\r\e", '  a||z', [1, 0]
    assert_edit '  a|z', "o  \e", '  a|    |z'
    assert_edit '  a|z', 'o', '  a|  |z', [1, 2]
    @editor.handle_ctrl_c_interrupt
    assert_equal ['  a', '', 'z'], @editor.buffer_of_lines
  end

  def test_smartindent_around_braces
    @editor.settings.set(:smartindent, true)
    assert_edit '  if x {|z', "ob\e", '  if x {|    b|z', [1, 4]
    assert_edit '  a {|z', "Ob\e", '  b|  a {|z'
    assert_edit '  }|z', "Ob\e", '    b|  }|z'
  end

  def test_smartindent_aligns_a_closing_brace
    @editor.settings.set(:smartindent, true)
    assert_edit '  x {|    y { }|    a|z', "jjo}\e", '  x {|    y { }|    a|  }|z', [3, 2]
    assert_edit '  x {|z', "A\ra\r}\e", '  x {|    a|  }|z'
    assert_edit '  x {|z', "oa }\e", '  x {|    a }|z'
    assert_edit '  a|z', "o}\e", '  a|}|z', [1, 0]
    assert_edit '    a|z', "A\r}\e", '    a|  }|z', [1, 2]
    assert_edit '    a|z', "o  }\e", '    a|      }|z'
  end

  def test_changing_lines_keeps_the_indent
    %W[ccx\e Sx\e Vcx\e Vsx\e].each do |keys|
      assert_edit '  a|z', keys, '  x|z', [0, 2]
      assert_edit '  a|z', "#{keys}u", '  a|z'
    end
    %W[2ccx\e 2Sx\e cjx\e Vjcx\e].each { |keys| assert_edit '  a|    b|z', keys, '  x|z', [0, 2] }
    assert_edit '    a|  b|z', "jckx\e", '    x|z'
    assert_edit '  a|  b|z', "ccx\ej.", '  x|  x|z'
    assert_edit '  a|z', "cc\e", '|z', [0, 0]
    assert_edit '  a|z', "S\e", '|z', [0, 0]
  end

  def test_S_honors_a_register_prefix
    @editor.write_register('old', :char)
    assert_edit '  a|z', "\"_Sx\e", '  x|z'
    assert_equal 'old', @editor.read_register.text
    assert_edit '  a|z', "Sx\e", '  x|z'
    assert_equal ['  a', :line], @editor.read_register.to_a
  end
end
