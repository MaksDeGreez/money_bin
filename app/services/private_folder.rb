# Checks for folders that hold personal data (saved receipt files, exported ground truth, reports of a data task):
# they must stay outside every git repository, as the Python tools require of their output folders. And the ways
# to write a private file there: readable by the owner only, never through a link.
#
# A caller resolves the folder once (`resolve`), checks that path and writes to that same path, so what was
# checked is what is written: a textual expansion would read `<link>/../reports` as a sibling of the link, while
# the filesystem goes through the link and up from where it points.
module PrivateFolder
  FILE_MODE = 0o600
  DIR_MODE = 0o700

  class Unresolvable < StandardError; end

  module_function

  # `path` as an absolute path with filesystem semantics: every component that exists is resolved through its
  # links (Pathname#realpath), `..` goes up from the real folder, and the components that do not exist yet are
  # appended as they are. A leading `~` is the home folder. Raises Unresolvable for a dangling link, and for a
  # file in the place of a folder (the filesystem refuses `<file>/../x`; walking up from the file would not).
  def resolve(path)
    text = path.to_s
    text = text.sub(/\A~(?=\/|\z)/, Dir.home)
    text = File.join(Dir.pwd, text) unless text.start_with?("/")
    current = Pathname("/")
    text.split("/").each do |part|
      next if part.empty? || part == "."
      raise Unresolvable, "a file is on the path where a folder must be" if current.exist? && !current.directory?

      if part == ".."
        current = current.parent
        next
      end
      candidate = current.join(part)
      if candidate.exist?
        current = candidate.realpath
      elsif candidate.symlink?
        raise Unresolvable, "a link on the path points nowhere"
      else
        current = candidate
      end
    end
    current
  end

  # Whether `path` (which may not exist yet) is inside a git working tree, after `resolve`. `.git` is a folder in
  # a normal checkout and a file in a linked worktree.
  def inside_git_repository?(path)
    resolve(path).ascend.any? { |folder| folder.join(".git").exist? }
  end

  # Creates `dir` and the folders above it that are missing, readable by the owner only.
  def create(dir)
    FileUtils.mkdir_p(dir.to_s, mode: DIR_MODE)
  end

  # Writes `path` through a new temporary file (a random name, created exclusively, never through a link, mode
  # 0600) that the block fills, renamed over `path` once the block returns. The file is opened before the block
  # runs, so a folder that cannot take it fails before anything else happens; when the block raises, nothing is
  # left behind. Returns the block's value.
  def write_file(path)
    temporary = "#{path}.#{SecureRandom.hex(6)}.tmp"
    result = File.open(temporary, File::WRONLY | File::CREAT | File::EXCL | File::NOFOLLOW, FILE_MODE) do |file|
      file.chmod(FILE_MODE)
      yield file
    end
    File.rename(temporary, path)
    result
  ensure
    FileUtils.rm_f(temporary) if temporary && File.exist?(temporary)
  end

  # Creates `path` exclusively (it must not exist; never through a link), mode 0600, under its final name, and
  # returns it open for writing; the caller closes it. Nothing here removes it: a run that stops partway leaves
  # what it wrote. Raises SystemCallError when it cannot be created.
  def create_file(path)
    File.open(path.to_s, File::WRONLY | File::CREAT | File::EXCL | File::NOFOLLOW, FILE_MODE).tap { |file| file.chmod(FILE_MODE) }
  end
end
