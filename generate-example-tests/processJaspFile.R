# Generates the unit test of one JASP file of a module, runs it, and accepts its new snapshots.
#
# Usage: Rscript processJaspFile.R <moduleDir> <jaspFile> <source> <accept> <resultFile>
#
#   source  library (inst/examples), verified or other (tests/testthat/jaspfiles/<source>)
#   accept  new:  accept the snapshots that have no reference yet (a new test, or a new table or plot of a test);
#                 a changed reference stays a candidate (*.new.*) to review with jaspTools::reviewSnapshots()
#           all:  also accept the changed references
#           none: accept nothing
#
# generateExampleTests.R runs this in its own R process per JASP file, with a time limit: an analysis can crash R
# or never finish. The result (a JSON object) is written to resultFile.

args <- commandArgs(trailingOnly = TRUE)
if (length(args) != 5L)
  stop("Usage: Rscript processJaspFile.R <moduleDir> <jaspFile> <source> <accept> <resultFile>")

moduleDir  <- normalizePath(args[[1L]], mustWork = TRUE)
jaspFile   <- normalizePath(args[[2L]], mustWork = TRUE)
source     <- args[[3L]]
accept     <- match.arg(args[[4L]], c("new", "all", "none"))
resultFile <- args[[5L]]

result <- list(file = jaspFile, source = source, status = "failed", test = NULL, error = NULL,
               warnings = character(), analyses = character(), accepted = character(), pending = character(),
               firstRun = NULL, finalRun = NULL)
writeResult <- function() {
  writeLines(jsonlite::toJSON(result, auto_unbox = TRUE, null = "null", pretty = TRUE), resultFile, useBytes = TRUE)
}

testDir <- file.path(moduleDir, "tests", "testthat")
snapDir <- file.path(testDir, "_snaps")

regexEscape <- function(x) gsub("([][{}()+*^$|\\\\?.])", "\\\\\\1", x)

# Runs the test file in this process, as the module's tests/testthat.R does (jaspTools::runTestsTravis):
# NOT_CRAN so that vdiffr compares the plots, and CI unset so that new snapshots are written like they are locally.
runTest <- function(testFile) {
  context <- sub("[.][Rr]$", "", sub("^test[-_]?", "", basename(testFile)))
  results <- withr::with_envvar(c(NOT_CRAN = "true", CI = "false", TESTTHAT_PARALLEL = "false"), {
    jaspTools:::runModuleTestDir(testDir, filter = paste0("^", regexEscape(context), "$"),
                                 reporter = "summary", stop_on_failure = FALSE, stop_on_warning = FALSE)
  })
  results <- as.data.frame(results)
  list(tests   = nrow(results),
       passed  = sum(results$failed == 0L & !results$error & !results$skipped),
       failed  = sum(results$failed > 0L & !results$error),
       errors  = sum(results$error),
       skipped = sum(results$skipped))
}

# The snapshot ids (paths in tests/testthat/_snaps) of the test file that have a candidate, and their review details.
pendingSnapshots <- function(testFile) {
  ids <- jaspTools:::snapshotReviewIds(moduleDir, files = testFile)
  lapply(stats::setNames(ids, ids), function(id) jaspTools:::snapshotReviewItem(snapDir, id))
}

# Accepts candidates through jaspTools::applySnapshotReview(), as a developer does in the snapshot review page, so
# a figure is accepted together with its ggplot structure.
acceptSnapshots <- function(items) {
  if (length(items) == 0L)
    return(character())

  decisions <- lapply(unname(items), function(item) {
    decision <- list(id = item$id, action = "accept", comment = "Accepted by jasp-actions/generate-example-tests",
                     baselineHash = item$baselineHash, candidateHash = item$candidateHash,
                     structureBaselineHash = item$structureBaselineHash,
                     structureCandidateHash = item$structureCandidateHash)
    if (isTRUE(item$removeStructure))
      decision$removeStructure <- TRUE
    decision
  })
  decisionsFile <- tempfile("decisions", fileext = ".json")
  writeLines(jsonlite::toJSON(list(version = 2L, decisions = decisions), auto_unbox = TRUE, null = "null"),
             decisionsFile)
  applied <- jaspTools::applySnapshotReview(decisionsFile, modulePath = moduleDir)
  applied$id[applied$status %in% c("accepted", "already accepted")]
}

main <- function() {
  library(jaspTools)
  jaspTools::setPkgOption("module.dirs", moduleDir)
  # The workflow installed the module from the checkout
  jaspTools::setPkgOption("reinstall.modules", FALSE)

  description  <- jaspSyntax::parseModuleDescription(moduleDir)
  pkgAnalyses  <- names(description$analyses)
  testFile     <- file.path(testDir, paste0("test-", source, "-", tools::file_path_sans_ext(basename(jaspFile)), ".R"))
  testExisted  <- file.exists(testFile)
  result$analyses <<- vapply(jaspSyntax::readAnalysisResultsFromJaspFile(jaspFile),
                             function(analysis) if (is.null(analysis$name)) "" else analysis$name, "")

  # A verified test was checked by hand: only make one when it is missing
  overwrite <- source != "verified"
  if (testExisted && !overwrite) {
    result$status <<- "skipped"
    result$test   <<- basename(testFile)
    return(invisible())
  }

  generated <- withCallingHandlers(
    jaspTools:::makeTestsFromSingleJASPFile(jaspFile, module.dir = moduleDir, sourceFolder = source,
                                            overwrite = overwrite, pkgAnalyses = pkgAnalyses),
    warning = function(w) {
      result$warnings <<- c(result$warnings, conditionMessage(w))
      invokeRestart("muffleWarning")
    }
  )

  if (is.null(generated)) {
    result$status <<- "noTests"
    return(invisible())
  }
  result$test <<- basename(testFile)

  # Plots are only written when the test runs; the tables were written by the generator.
  result$firstRun <<- runTest(testFile)

  items <- pendingSnapshots(testFile)
  toAccept <- switch(accept,
    all  = items,
    new  = Filter(function(item) is.null(item$baselineHash), items),
    none = list()
  )
  result$accepted <<- acceptSnapshots(toAccept)

  if (length(result$accepted) > 0L)
    result$finalRun <<- runTest(testFile)
  else
    result$finalRun <<- result$firstRun

  result$pending <<- names(pendingSnapshots(testFile))
  result$status  <<- if (testExisted) "regenerated" else "generated"
}

tryCatch(main(), error = function(e) {
  result$error <<- conditionMessage(e)
  message("Error: ", conditionMessage(e))
})
# Not in on.exit(): Rscript does not run that at the top level
writeResult()
