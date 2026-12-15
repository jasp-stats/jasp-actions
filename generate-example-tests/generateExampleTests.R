# Generates a unit test for each analysis of the JASP files of a module whose test is missing or out of date.
#
# Usage: Rscript generateExampleTests.R <moduleDir> <outputDir>
#
# Settings (environment variables):
#   SOURCES          Comma-separated example sources: library (inst/examples/*.jasp), verified and other
#                    (tests/testthat/jaspfiles/<source>/*.jasp). Default: library,verified,other.
#   FILES            Empty: every JASP file whose test is missing or older than the file (see isUpToDate).
#                    "all": every JASP file. Otherwise the JASP files to regenerate, relative to the module,
#                    separated by newlines or commas.
#   ACCEPT           Which snapshots to accept (see processJaspFile.R): new (default), all or none.
#   TIMEOUT_MINUTES  Time limit per JASP file (default 30): some analyses never finish.
#   DRY_RUN          true: only report (and set the output todo to) the number of tests to generate or remove.
#
# The test of `inst/examples/<name>.jasp` is tests/testthat/test-library-<name>.R, the one of
# `tests/testthat/jaspfiles/<source>/<name>.jasp` is tests/testthat/test-<source>-<name>.R (jaspTools::makeTestsFromExamples).
# A test is up to date when the last commit that changed it comes after (descends from) the last commit that changed its
# JASP file. Deciding from the history rather than from the diff of a push means that a run that failed, was skipped or
# was cancelled is caught up by the next one, and that a test a developer regenerated in the same commit is left alone.
#
# A generated test whose JASP file was removed is removed with its snapshots. Tests written by hand (without the
# "auto-generated" header) and verified tests that exist are never changed.
#
# Writes <outputDir>/results.json, <outputDir>/summary.md and, when snapshots wait for review,
# <outputDir>/snapshot-review.html. Exits with status 0 unless the module cannot be processed at all: the failures
# of single files are in results.json (the caller decides).

args <- commandArgs(trailingOnly = TRUE)
if (length(args) != 2L)
  stop("Usage: Rscript generateExampleTests.R <moduleDir> <outputDir>")

moduleDir <- normalizePath(args[[1L]], mustWork = TRUE)
outputDir <- args[[2L]]
dir.create(outputDir, recursive = TRUE, showWarnings = FALSE)
outputDir <- normalizePath(outputDir)

envOr <- function(name, default) {
  value <- Sys.getenv(name)
  if (nzchar(value)) value else default
}

validSources <- c("library", "verified", "other")
sources <- trimws(strsplit(envOr("SOURCES", "library,verified,other"), ",", fixed = TRUE)[[1L]])
sources <- sources[nzchar(sources)]
if (length(sources) == 0L || !all(sources %in% validSources))
  stop("SOURCES must be a comma-separated list of ", paste(validSources, collapse = ", "))

accept <- envOr("ACCEPT", "new")
if (!accept %in% c("new", "all", "none"))
  stop("ACCEPT must be new, all or none")

timeoutMinutes <- suppressWarnings(as.numeric(envOr("TIMEOUT_MINUTES", "30")))
if (is.na(timeoutMinutes) || timeoutMinutes <= 0)
  stop("TIMEOUT_MINUTES must be a positive number")

requested <- trimws(unlist(strsplit(Sys.getenv("FILES"), "[,\n]")))
requested <- requested[nzchar(requested)]
regenerateAll <- identical(requested, "all")

rscript     <- file.path(R.home("bin"), "Rscript")
childScript <- file.path(dirname(normalizePath(sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)))),
                         "processJaspFile.R")
testDir     <- file.path(moduleDir, "tests", "testthat")
generatedHeader <- "# This test file was auto-generated from a JASP example file."

# ---- git ---------------------------------------------------------------------------------------------------------

git <- function(...) {
  out <- suppressWarnings(system2("git", c("-C", shQuote(moduleDir), ...), stdout = TRUE, stderr = TRUE))
  status <- attr(out, "status")
  list(status = if (is.null(status)) 0L else status, output = out)
}

if (git("rev-parse", "--is-inside-work-tree")$status != 0L)
  stop(moduleDir, " is not a git checkout: the history decides which tests are out of date.")
if (identical(git("rev-parse", "--is-shallow-repository")$output, "true"))
  stop("The checkout is shallow: check out the module with `fetch-depth: 0`, the history decides which tests are out of date.")

relativePath <- function(path) substring(normalizePath(path, mustWork = FALSE), nchar(moduleDir) + 2L)

# The last commit that changed `path`, or NA when it has uncommitted changes or was never committed.
lastCommit <- function(path) {
  rel <- relativePath(path)
  if (length(git("status", "--porcelain", "--", shQuote(rel))$output) > 0L)
    return(NA_character_)
  commit <- git("log", "-1", "--format=%H", "--", shQuote(rel))$output
  if (length(commit) == 0L || !nzchar(commit[[1L]])) NA_character_ else commit[[1L]]
}

isAncestor <- function(ancestor, descendant) git("merge-base", "--is-ancestor", ancestor, descendant)$status == 0L

# ---- the module ----------------------------------------------------------------------------------------------------

if (!file.exists(file.path(moduleDir, "DESCRIPTION")) || !file.exists(file.path(moduleDir, "inst", "Description.qml"))) {
  message(moduleDir, " is not a JASP module (no DESCRIPTION or inst/Description.qml), nothing to do.")
  quit(save = "no", status = 0L)
}

sourceDir <- function(source) {
  if (source == "library") file.path(moduleDir, "inst", "examples")
  else                     file.path(testDir, "jaspfiles", source)
}

testFileFor <- function(source, jaspFile)
  file.path(testDir, paste0("test-", source, "-", tools::file_path_sans_ext(basename(jaspFile)), ".R"))

testContext <- function(testFile) sub("[.][Rr]$", "", sub("^test[-_]?", "", basename(testFile)))

readTest <- function(testFile) readLines(testFile, warn = FALSE, encoding = "UTF-8")

isGenerated <- function(testFile) generatedHeader %in% readTest(testFile)

# Whether the test reads its JASP file where `source` keeps it. Tests made by older jaspTools versions read
# library files from tests/testthat/jaspfiles/library/, which this action leaves alone.
readsFromSource <- function(testFile, source) {
  code <- paste(readTest(testFile), collapse = "\n")
  # libraryExamplePath() since the tests also run under covr, test_path("..", "..", "inst", "examples", ...) before
  if (source == "library") grepl("libraryExamplePath(", code, fixed = TRUE) || grepl('"inst", "examples"', code, fixed = TRUE)
  else                     grepl(sprintf('test_path("jaspfiles", "%s"', source), code, fixed = TRUE)
}

# ---- what to do ----------------------------------------------------------------------------------------------------

jobs <- list()    # JASP files to (re)generate
notes <- list()   # files left alone, with the reason

addNote <- function(file, reason) notes[[length(notes) + 1L]] <<- list(file = relativePath(file), reason = reason)

for (source in sources) {
  jaspFiles <- list.files(sourceDir(source), pattern = "\\.jasp$", full.names = TRUE)
  for (jaspFile in jaspFiles) {
    rel      <- relativePath(jaspFile)
    testFile <- testFileFor(source, jaspFile)
    exists   <- file.exists(testFile)

    if (length(requested) > 0L && !regenerateAll && !rel %in% requested)
      next

    if (exists && !isGenerated(testFile)) {
      addNote(jaspFile, sprintf("`%s` was not generated from it, it is left alone", basename(testFile)))
      next
    }
    if (exists && source == "verified") {
      if (length(requested) > 0L || !isTRUE(isAncestor(lastCommit(jaspFile), lastCommit(testFile))))
        addNote(jaspFile, sprintf("`%s` is a verified test, regenerate it by hand", basename(testFile)))
      next
    }

    if (exists && length(requested) == 0L) {
      jaspCommit <- lastCommit(jaspFile)
      testCommit <- lastCommit(testFile)
      if (!is.na(jaspCommit) && !is.na(testCommit) && isAncestor(jaspCommit, testCommit))
        next
    }

    jobs[[length(jobs) + 1L]] <- list(file = jaspFile, source = source, test = testFile)
  }
}

missingRequests <- setdiff(requested, c("all", vapply(jobs, function(job) relativePath(job$file), ""),
                                        vapply(notes, `[[`, "", "file")))
for (file in missingRequests)
  notes[[length(notes) + 1L]] <- list(file = file, reason = "not a JASP file of the selected sources")

# Generated tests whose JASP file is gone (verified tests are only reported)
removed <- character()
for (source in sources) {
  tests <- list.files(testDir, pattern = paste0("^test-", source, "-.*[.][Rr]$"), full.names = TRUE)
  for (testFile in tests) {
    name <- sub(paste0("^test-", source, "-"), "", tools::file_path_sans_ext(basename(testFile)))
    if (file.exists(file.path(sourceDir(source), paste0(name, ".jasp"))))
      next
    if (!isGenerated(testFile) || !readsFromSource(testFile, source))
      next
    if (source == "verified") {
      addNote(testFile, "its JASP file was removed; it is a verified test, remove it by hand")
      next
    }
    removed <- c(removed, relativePath(testFile))
  }
}

for (job in jobs)
  message("To generate: ", relativePath(job$test), " from ", relativePath(job$file))
for (test in removed)
  message("To remove: ", test, " (its JASP file is gone)")

githubOutput <- Sys.getenv("GITHUB_OUTPUT")
todo <- length(jobs) + length(removed)
if (isTRUE(as.logical(envOr("DRY_RUN", "false")))) {
  message(todo, " test file(s) to generate or remove")
  if (nzchar(githubOutput))
    cat(sprintf("todo=%d\n", todo), file = githubOutput, append = TRUE)
  quit(save = "no", status = 0L)
}

for (test in removed) {
  unlink(file.path(moduleDir, test))
  unlink(file.path(testDir, "_snaps", testContext(test)), recursive = TRUE)
}

# ---- generate ------------------------------------------------------------------------------------------------------

# Puts back the test of a JASP file as it was in the checkout, e.g. when generating it was interrupted.
restoreTest <- function(testFile) {
  paths <- c(relativePath(testFile), relativePath(file.path(testDir, "_snaps", testContext(testFile))))
  git("checkout", "HEAD", "--", shQuote(paths))
  git("clean", "-fdq", "--", shQuote(paths))
}

timeoutCommand <- Sys.which(c("timeout", "gtimeout"))
timeoutCommand <- timeoutCommand[nzchar(timeoutCommand)][1L]

results <- list()
for (job in jobs) {
  rel <- relativePath(job$file)
  message("\n::group::", rel)
  resultFile <- tempfile("result", fileext = ".json")
  childArgs  <- c(shQuote(childScript), shQuote(moduleDir), shQuote(job$file), job$source, accept, shQuote(resultFile))

  started <- Sys.time()
  status <- if (is.na(timeoutCommand)) {
    system2(rscript, childArgs)
  } else {
    system2(timeoutCommand, c("--kill-after=60", sprintf("%gm", timeoutMinutes), shQuote(rscript), childArgs))
  }
  minutes <- round(as.numeric(difftime(Sys.time(), started, units = "mins")), 1)

  result <- if (file.exists(resultFile)) jsonlite::read_json(resultFile, simplifyVector = TRUE) else list()
  result$file    <- rel
  result$source  <- job$source
  result$minutes <- minutes
  if (status %in% c(124L, 137L)) {
    result$status <- "timeout"
    result$error  <- sprintf("did not finish within %g minutes", timeoutMinutes)
  } else if (is.null(result$status)) {
    result$status <- "failed"
    result$error  <- sprintf("R exited with status %d before it reported a result", status)
  }

  # A failed file contributes nothing, so that a half-written test or stray candidates do not end up in the commit
  if (result$status %in% c("failed", "timeout"))
    restoreTest(job$test)
  unlink(file.path(testDir, "_snaps", ".jaspTools-review-lock"), recursive = TRUE)

  message(rel, ": ", result$status, if (!is.null(result$error)) paste0(" (", result$error, ")"))
  message("::endgroup::")
  results[[length(results) + 1L]] <- result
}

# ---- report --------------------------------------------------------------------------------------------------------

count <- function(run, field) if (is.null(run) || is.null(run[[field]])) 0L else run[[field]]

pending <- unlist(lapply(results, `[[`, "pending"))
if (length(pending) > 0L) {
  library(jaspTools)
  jaspTools::reviewSnapshots(moduleDir, output = file.path(outputDir, "snapshot-review.html"), open = FALSE)
}

statusOf <- vapply(results, `[[`, "", "status")
failed   <- sum(statusOf %in% c("failed", "timeout"))
failing  <- sum(vapply(results, function(r) count(r$finalRun, "failed") + count(r$finalRun, "errors") > 0L, logical(1L)))

md <- c("## Unit tests from JASP files", "")
if (length(jobs) == 0L && length(removed) == 0L) {
  md <- c(md, "All tests of the JASP files are up to date.", "")
} else {
  md <- c(md, "| JASP file | Result | Test | Tests passing | Snapshots accepted | Snapshots to review | Minutes |",
              "|---|---|---|---|---|---|---|")
  for (r in results) {
    run <- r$finalRun
    passing <- if (is.null(run)) "" else sprintf("%d / %d", count(run, "passed"), count(run, "tests"))
    md <- c(md, sprintf("| `%s` | %s | %s | %s | %d | %d | %s |",
                        r$file,
                        switch(r$status, generated = "new test", regenerated = "regenerated", skipped = "skipped",
                               noTests = "no analysis of this module", timeout = ":x: timeout", ":x: failed"),
                        if (is.null(r$test)) "" else paste0("`", r$test, "`"),
                        passing, length(r$accepted), length(r$pending), format(r$minutes)))
  }
  for (test in removed)
    md <- c(md, sprintf("| | removed (its JASP file is gone) | `%s` | | | | |", basename(test)))
  md <- c(md, "")
}

details <- Filter(function(r) !is.null(r$error) || length(r$warnings) > 0L, results)
if (length(details) > 0L) {
  md <- c(md, "### Errors and warnings", "")
  for (r in details) {
    md <- c(md, sprintf("<details><summary><code>%s</code></summary>", r$file), "", "```")
    if (!is.null(r$error)) md <- c(md, paste("Error:", r$error))
    md <- c(md, unlist(r$warnings), "```", "", "</details>", "")
  }
}

if (length(notes) > 0L) {
  md <- c(md, "### Left alone", "")
  md <- c(md, vapply(notes, function(n) sprintf("- `%s`: %s", n$file, n$reason), ""), "")
}

if (length(pending) > 0L)
  md <- c(md, "### Snapshots to review", "",
          "Some references changed. Their candidates (`*.new.*` in `tests/testthat/_snaps`) are committed with this change:",
          "check out this branch and review them with `jaspTools::reviewSnapshots()`, or open `snapshot-review.html` of the",
          "workflow artifact, export the decisions and apply them with `jaspTools::applySnapshotReview()`.", "",
          paste0("- `", pending, "`"), "")

writeLines(md, file.path(outputDir, "summary.md"), useBytes = TRUE)
writeLines(jsonlite::toJSON(list(results = results, removed = removed, notes = notes,
                                 failed = failed, failing = failing, pending = length(pending)),
                            auto_unbox = TRUE, null = "null", pretty = TRUE),
           file.path(outputDir, "results.json"), useBytes = TRUE)

message(sprintf("\n%d JASP file(s) processed, %d failed, %d test file(s) with failing tests, %d removed, %d snapshot(s) to review",
                length(results), failed, failing, length(removed), length(pending)))

if (nzchar(githubOutput))
  cat(sprintf("failed=%d\nfailing=%d\npending=%d\nprocessed=%d\nremoved=%d\n",
              failed, failing, length(pending), length(results), length(removed)),
      file = githubOutput, append = TRUE)
