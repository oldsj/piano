// Package optdeps keeps go.mod the same in every project made from the template, whichever of
// the template's options the project was generated with. optional.go imports the modules that
// only an option's code uses, behind a build tag nothing sets, so `go mod tidy` keeps them in
// go.mod and go.sum, nothing here is ever compiled into the binary, and `copier update` can change
// an option or a version without a conflict in go.mod.
//
// A module listed there and unused by this project costs a line in go.mod. To drop one for good,
// delete its import and run `go mod tidy`; later template updates to that line then need merging
// by hand.
package optdeps
