# frozen_string_literal: true

require_relative 'test_helper'
require 'tmpdir'

class TestExMoreCommands < Test::Unit::TestCase
  def setup
    @editor = Rvim::Editor.new(Reline.core.config)
    @editor.config.editing_mode = :vi_command
    @dir = Dir.mktmpdir
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def buf(*lines, line: 0)
    @editor.instance_variable_set(:@buffer_of_lines, lines.map { |l| +l })
    @editor.instance_variable_set(:@line_index, line)
    @editor.instance_variable_set(:@byte_pointer, 0)
  end

  def ex(str)
    Rvim::Command.execute(@editor, Rvim::Command.parse(str))
  end

  def lines = @editor.buffer_of_lines

  def file(name, content)
    path = File.join(@dir, name)
    File.write(path, content)
    path
  end

  # -- writing ----------------------------------------------------------

  def test_write_to_other_file_keeps_buffer_name_and_modified
    path = file('a.txt', "a\n")
    @editor.open(path)
    @editor.buffer_of_lines[0] = +'changed'
    @editor.modified = true
    other = File.join(@dir, 'b.txt')
    ex(":w #{other}")
    assert_equal "changed\n", File.read(other)
    assert_equal path, @editor.filepath
    assert_true @editor.modified
  end

  def test_write_refuses_to_clobber_other_file_without_bang
    path = file('a.txt', "a\n")
    other = file('b.txt', "precious\n")
    @editor.open(path)
    ex(":w #{other}")
    assert_equal "precious\n", File.read(other)
    assert_match(/E13/, @editor.status_message)
    ex(":w! #{other}")
    assert_equal "a\n", File.read(other)
  end

  def test_write_unnamed_buffer_adopts_name
    @editor.open(nil)
    target = File.join(@dir, 'new.txt')
    ex(":w #{target}")
    assert_equal target, @editor.filepath
    assert_true File.exist?(target)
  end

  def test_range_write
    path = file('a.txt', "1\n2\n3\n")
    @editor.open(path)
    out = File.join(@dir, 'part.txt')
    ex(":2,3w #{out}")
    assert_equal "2\n3\n", File.read(out)
    assert_equal "1\n2\n3\n", File.read(path)
  end

  def test_append_write
    path = file('a.txt', "x\n")
    log = file('log.txt', "old\n")
    @editor.open(path)
    ex(":w >> #{log}")
    ex(":w>>#{log}")
    assert_equal "old\nx\nx\n", File.read(log)
  end

  def test_write_to_command
    path = file('a.txt', "hello\n")
    @editor.open(path)
    ex(':w !tr a-z A-Z')
    assert_equal ['HELLO'], @editor.instance_variable_get(:@list_view).lines
    assert_equal "hello\n", File.read(path)
    assert_false File.exist?(File.join(Dir.pwd, '!tr'))
  end

  def test_update_only_writes_when_modified
    path = file('a.txt', "a\n")
    @editor.open(path)
    File.write(path, "external\n")
    ex(':update')
    assert_equal "external\n", File.read(path)
    @editor.modified = true
    # The file changed on disk meanwhile, so a plain :update is refused
    # (W12); ! overrides.
    ex(':update!')
    assert_equal "a\n", File.read(path)
  end

  def test_xit_does_not_write_unmodified
    path = file('a.txt', "a\n")
    @editor.open(path)
    File.write(path, "external\n")
    ex(':x')
    assert_equal "external\n", File.read(path)
    assert_true @editor.quit?
  end

  def test_saveas_renames
    path = file('a.txt', "a\n")
    @editor.open(path)
    target = File.join(@dir, 'b.txt')
    ex(":saveas #{target}")
    assert_equal target, @editor.filepath
    assert_equal "a\n", File.read(target)
  end

  # -- undo / redo ------------------------------------------------------

  def test_undo_redo_commands
    @editor.open(nil)
    %w[i a b c].each { |c| @editor.feed_key(c) }
    @editor.feed_key("\e")
    assert_equal ['abc'], lines
    ex(':undo')
    assert_equal [''], lines
    ex(':redo')
    assert_equal ['abc'], lines
  end

  # -- windows ----------------------------------------------------------

  def test_only_and_close
    @editor.open(nil)
    @editor.split_horizontal
    @editor.split_horizontal
    assert_equal 3, @editor.windows.size
    ex(':close')
    assert_equal 2, @editor.windows.size
    ex(':only')
    assert_equal 1, @editor.windows.size
    ex(':close')
    assert_match(/E444/, @editor.status_message)
  end

  def test_new_and_vnew_open_empty_buffers
    path = file('a.txt', "a\n")
    @editor.open(path)
    ex(':new')
    assert_equal 2, @editor.windows.size
    assert_nil @editor.filepath
    ex(':new')
    assert_equal 3, @editor.windows.size
    ex(':only')
    ex(':vnew')
    assert_equal 2, @editor.windows.size
  end

  def test_wincmd
    @editor.open(nil)
    @editor.split_horizontal
    ex(':wincmd o')
    assert_equal 1, @editor.windows.size
  end

  def test_ctrl_w_o
    @editor.open(nil)
    @editor.split_horizontal
    @editor.feed_key("\x17")
    @editor.feed_key('o')
    assert_equal 1, @editor.windows.size
  end

  def test_enew_refuses_when_modified
    path = file('a.txt', "a\n")
    @editor.settings.set(:hidden, false)
    @editor.open(path)
    @editor.modified = true
    ex(':enew')
    assert_equal path, @editor.filepath
    ex(':enew!')
    assert_nil @editor.filepath
  end

  # -- buffers / quickfix -------------------------------------------------

  def test_bfirst_blast
    a = file('a.txt', "a\n")
    b = file('b.txt', "b\n")
    c = file('c.txt', "c\n")
    [a, b, c].each { |p| @editor.open(p) }
    ex(':bfirst')
    assert_equal a, @editor.filepath
    ex(':blast')
    assert_equal c, @editor.filepath
  end

  def test_cfirst_clast
    a = file('a.txt', "x\ny\nz\n")
    @editor.quickfix.set([
      Rvim::Quickfix::Entry.new(file: a, line: 1, col: 1, text: 'one'),
      Rvim::Quickfix::Entry.new(file: a, line: 3, col: 1, text: 'three'),
    ])
    ex(':clast')
    assert_equal 2, @editor.line_index
    ex(':cfirst')
    assert_equal 0, @editor.line_index
  end

  # -- marks ------------------------------------------------------------

  def test_mark_and_k
    buf('1', '2', '3', '4')
    ex(':3mark a')
    ex(':2ka')
    ex(':4kb')
    ex(":'a,'bd")
    assert_equal %w[1], lines
  end

  def test_delmarks
    buf('1', '2', '3')
    marks = @editor.instance_variable_get(:@marks)
    %w[a b c d].each { |m| marks.set(m, 0, 0) }
    ex(':delmarks a c-d')
    assert_nil marks.get('a', @editor)
    assert_not_nil marks.get('b', @editor)
    assert_nil marks.get('d', @editor)
    ex(':delm!')
    assert_nil marks.get('b', @editor)
  end

  # -- shifting -----------------------------------------------------------

  def test_ex_shift_right_and_left
    @editor.settings.set(:shiftwidth, 2)
    @editor.settings.set(:expandtab, true)
    buf('a', 'b', 'c')
    ex(':1,2>')
    assert_equal ['  a', '  b', 'c'], lines
    ex(':%>>')
    assert_equal ['      a', '      b', '    c'], lines
    ex(':%<<<')
    assert_equal ['a', 'b', 'c'], lines
  end

  def test_shift_with_count
    @editor.settings.set(:shiftwidth, 4)
    @editor.settings.set(:expandtab, true)
    buf('a', 'b', 'c')
    ex(':> 2')
    assert_equal ['    a', '    b', 'c'], lines
  end

  def test_unindent_tab_indented_line
    @editor.settings.set(:shiftwidth, 8)
    buf("\t\tx")
    ex(':<')
    assert_equal ["\tx"], lines
  end

  def test_noexpandtab_shift_uses_tabs
    @editor.settings.set(:shiftwidth, 4)
    @editor.settings.set(:tabstop, 8)
    @editor.settings.set(:expandtab, false)
    buf('    x')
    ex(':>')
    assert_equal ["\tx"], lines
  end

  def test_shift_skips_blank_lines
    @editor.settings.set(:expandtab, true)
    buf('a', '', 'b')
    ex(':%>')
    assert_equal ['  a', '', '  b'], lines
  end

  # -- insert -----------------------------------------------------------

  def test_startinsert_and_bang
    buf('abc')
    ex(':startinsert!')
    assert_equal :vi_insert, @editor.editing_mode_label
    assert_equal 3, @editor.byte_pointer
    ex(':stopinsert')
    assert_equal :vi_command, @editor.editing_mode_label
  end

  # -- parsing doesn't collide with existing commands --------------------

  def test_parse_collisions
    assert_equal :redir, Rvim::Command.parse(':redir END').verb
    assert_equal :redo, Rvim::Command.parse(':red').verb
    assert_equal :keepjumps, Rvim::Command.parse(':keepjumps normal gg').verb
    assert_equal :map, Rvim::Command.parse(':map a b').verb
  end
end

class TestWriteSafety < Test::Unit::TestCase
  def setup
    @editor = Rvim::Editor.new(Reline.core.config)
    @dir = Dir.mktmpdir
    @path = File.join(@dir, 'f.txt')
    File.write(@path, "a\n")
    @editor.open(@path)
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def ex(str)
    Rvim::Command.execute(@editor, Rvim::Command.parse(str))
  end

  def touch_externally(content)
    File.write(@path, content)
    t = Time.now + 5
    File.utime(t, t, @path)
  end

  def test_repeated_writes_are_not_flagged_as_external_changes
    @editor.buffer_of_lines[0] = +'b'
    @editor.modified = true
    ex(':w')
    @editor.buffer_of_lines[0] = +'c'
    @editor.modified = true
    ex(':w')
    assert_equal "c\n", File.read(@path)
    assert_false @editor.current_buffer.file_changed_externally?
  end

  def test_refuses_to_clobber_external_change
    touch_externally("from git\n")
    @editor.buffer_of_lines[0] = +'mine'
    @editor.modified = true
    ex(':w')
    assert_equal "from git\n", File.read(@path)
    assert_match(/W12/, @editor.status_message)
    ex(':w!')
    assert_equal "mine\n", File.read(@path)
  end

  def test_wq_does_not_quit_when_write_refused
    touch_externally("from git\n")
    @editor.modified = true
    ex(':wq')
    assert_false @editor.quit?
    assert_match(/W12/, @editor.status_message)
  end

  def test_wq_quits_after_successful_write
    @editor.modified = true
    ex(':wq')
    assert_true @editor.quit?
  end
end
