/// An entity-component store in native memory that several isolates read at
/// one address, with tables generated from a schema, change versions,
/// queries, systems and slots handed between isolates.
library;

export 'src/layout.dart';
export 'src/query.dart';
export 'src/schedule.dart';
export 'src/schema.dart';
export 'src/store.dart';
