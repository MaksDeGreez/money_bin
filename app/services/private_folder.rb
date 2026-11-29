# Checks for folders that hold personal data (saved receipt files, exported ground truth, reports of a data task):
# they must stay outside every git repository, as the Python tools require of their output folders. And the one
# way to write a private file there: readable by the owner only, never through a link.
module PrivateFolder
  FILE_MODE = 0o600
  DIR_MODE = 0o700

  module_function

  # Whether `path` (which may not exist yet) is inside a git working tree. `.git` is a folder in a normal
  # checkout and a file in a linked worktree. Symbolic links are resolved first (through the deepest folder
  # that exists), so a link from outside into a checkout is seen for what it is.
  def inside_git_repository?(path)
    expanded = Pathname(File.expand_path(path))
    existing = expanded.ascend.find(&:exist?)
    resolved = existing.realpath.join(expanded.relative_path_from(existing))
    resolved.ascend.any? { |folder| folder.join(".git").exist? }
  end

  # Creates `dir` and the folders above it that are missing, readable by the owner only.
  def create(dir)
    FileUtils.mkdir_p(dir, mode: DIR_MODE)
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
end
