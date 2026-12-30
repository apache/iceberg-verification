/*
 * Licensed to the Apache Software Foundation (ASF) under one
 * or more contributor license agreements.  See the NOTICE file
 * distributed with this work for additional information
 * regarding copyright ownership.  The ASF licenses this file
 * to you under the Apache License, Version 2.0 (the
 * "License"); you may not use this file except in compliance
 * with the License.  You may obtain a copy of the License at
 *
 *   http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing,
 * software distributed under the License is distributed on an
 * "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY
 * KIND, either express or implied.  See the License for the
 * specific language governing permissions and limitations
 * under the License.
 */
package org.apache.iceberg.verification;

import com.fasterxml.jackson.databind.JsonNode;
import java.io.File;
import java.io.IOException;
import java.math.BigDecimal;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.time.LocalDate;
import java.time.LocalDateTime;
import java.time.LocalTime;
import java.time.OffsetDateTime;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.TreeSet;
import java.util.UUID;
import java.util.stream.Stream;
import org.apache.hadoop.conf.Configuration;
import org.apache.iceberg.AppendFiles;
import org.apache.iceberg.DataFile;
import org.apache.iceberg.DeleteFile;
import org.apache.iceberg.FileMetadata;
import org.apache.iceberg.FileScanTask;
import org.apache.iceberg.HasTableOperations;
import org.apache.iceberg.IcebergBuild;
import org.apache.iceberg.MetadataColumns;
import org.apache.iceberg.MetricsConfig;
import org.apache.iceberg.PartitionKey;
import org.apache.iceberg.PartitionSpec;
import org.apache.iceberg.PartitionSpecParser;
import org.apache.iceberg.RowDelta;
import org.apache.iceberg.Schema;
import org.apache.iceberg.SchemaParser;
import org.apache.iceberg.StructLike;
import org.apache.iceberg.Table;
import org.apache.iceberg.TableProperties;
import org.apache.iceberg.UpdatePartitionSpec;
import org.apache.iceberg.UpdateSchema;
import org.apache.iceberg.data.GenericRecord;
import org.apache.iceberg.data.InternalRecordWrapper;
import org.apache.iceberg.data.Record;
import org.apache.iceberg.data.parquet.GenericParquetWriter;
import org.apache.iceberg.deletes.BaseDVFileWriter;
import org.apache.iceberg.deletes.EqualityDeleteWriter;
import org.apache.iceberg.deletes.PositionDelete;
import org.apache.iceberg.deletes.PositionDeleteWriter;
import org.apache.iceberg.expressions.Expressions;
import org.apache.iceberg.expressions.Literal;
import org.apache.iceberg.hadoop.HadoopTables;
import org.apache.iceberg.io.CloseableIterable;
import org.apache.iceberg.io.DataWriter;
import org.apache.iceberg.io.DeleteWriteResult;
import org.apache.iceberg.io.OutputFile;
import org.apache.iceberg.parquet.Parquet;
import org.apache.iceberg.transforms.Transforms;
import org.apache.iceberg.types.Type;
import org.apache.iceberg.types.TypeUtil;
import org.apache.iceberg.types.Types;
import org.apache.iceberg.util.CharSequenceSet;
import org.apache.iceberg.util.JsonUtil;
import org.apache.iceberg.variants.PhysicalType;
import org.apache.iceberg.variants.ShreddedObject;
import org.apache.iceberg.variants.ValueArray;
import org.apache.iceberg.variants.Variant;
import org.apache.iceberg.variants.VariantMetadata;
import org.apache.iceberg.variants.VariantValue;
import org.apache.iceberg.variants.Variants;

/**
 * Writes reference tables from the Input block in each table's README.md.
 *
 * <p>Tables are written at the sentinel path so the absolute paths the spec requires prior to v4
 * are correct in the committed bytes, with no rewriting afterwards.
 *
 * <p>Usage: {@code GenerateTables <reference-tables directory> <table name>...}. Each named table
 * is read from {@code <directory>/<name>/README.md} and written under the sentinel root, and its
 * index.json entry is printed.
 */
public class GenerateTables {

  static final String SENTINEL = "file:///tmp/iceberg-verification/reference-tables";
  static final String LOCAL_ROOT = "/tmp/iceberg-verification/reference-tables";

  public static void main(String[] args) throws IOException {
    if (args.length < 2) {
      throw new IllegalArgumentException(
          "Usage: GenerateTables <reference-tables directory> <table name>...");
    }

    // The consumer setup symlinks /tmp/iceberg-verification to a checkout. Writing through that
    // link would delete the committed corpus, so the generator refuses to run while it exists.
    Path base = Paths.get(LOCAL_ROOT).getParent();
    if (Files.isSymbolicLink(base) || Files.isSymbolicLink(Paths.get(LOCAL_ROOT))) {
      throw new IllegalStateException(
          base + " is a symlink. The generator deletes and rewrites " + LOCAL_ROOT
              + ", so remove the consumer symlink before running it.");
    }

    Path inputs = Paths.get(args[0]);
    HadoopTables tables = new HadoopTables(new Configuration());
    for (int i = 1; i < args.length; i += 1) {
      String name = args[i];
      JsonNode input = readInput(inputs.resolve(name).resolve("README.md"));
      Path dir = Paths.get(LOCAL_ROOT, name);
      if (Files.exists(dir)) {
        deleteRecursively(dir);
      }
      generate(tables, name, input);
    }

    System.out.println("\nIndex entries:\n" + indexEntries());
    System.out.println("Generated under " + LOCAL_ROOT);
  }

  /** The JSON block under the README's "## Input" heading. */
  static JsonNode readInput(Path readme) throws IOException {
    String text = new String(Files.readAllBytes(readme), StandardCharsets.UTF_8);
    int heading = text.indexOf("\n## Input\n");
    int start = text.indexOf("```json\n", heading);
    int end = text.indexOf("\n```", start + 8);
    if (heading < 0 || start < 0 || end < 0) {
      throw new IllegalArgumentException("No Input JSON block in " + readme);
    }
    return JsonUtil.mapper().readTree(text.substring(start + 8, end));
  }

  static void generate(HadoopTables tables, String name, JsonNode input) throws IOException {
    Schema schema = SchemaParser.fromJson(input.get("schema"));
    PartitionSpec spec = PartitionSpecParser.fromJson(schema, input.get("partition-spec"));
    int formatVersion = input.get("format-version").asInt();

    Map<String, String> props = new HashMap<>();
    props.put(TableProperties.FORMAT_VERSION, String.valueOf(formatVersion));
    Table table = tables.create(schema, spec, props, SENTINEL + "/" + name);

    for (JsonNode commit : input.get("commits")) {
      if (commit.has("data-files")) {
        appendFiles(table, commit.get("data-files"));
        continue;
      }
      if (commit.has("deletion-vector")) {
        addDeletionVector(table, commit.get("deletion-vector"));
        continue;
      }
      if (commit.has("position-deletes")) {
        addPositionDeletes(table, commit.get("position-deletes"));
        continue;
      }
      if (commit.has("equality-deletes")) {
        addEqualityDeletes(table, commit.get("equality-deletes"));
        continue;
      }
      if (commit.has("schema-updates")) {
        updateSchema(table, commit.get("schema-updates"));
        continue;
      }
      if (commit.has("spec-updates")) {
        updateSpec(table, commit.get("spec-updates"));
        continue;
      }
      if (commit.has("overwrite")) {
        overwrite(table, commit.get("overwrite"));
        continue;
      }
      if (commit.has("rewrite-manifests")) {
        // Merges every live data manifest into one, so its entries are rewritten as EXISTING.
        table.rewriteManifests().clusterBy(file -> "all").commit();
        continue;
      }
      List<Record> records = new ArrayList<>();
      for (JsonNode row : commit.get("rows")) {
        records.add(record(table.schema().asStruct(), row));
      }
      DataFile file = write(table, commit.get("data-file").asText(), records);
      table.newAppend().appendFile(file).commit();
    }

    finish(table, name, input.get("description").asText());
  }

  /** Several data files in one append, each written as in a single-file commit. */
  static void appendFiles(Table table, JsonNode files) throws IOException {
    AppendFiles append = table.newAppend();
    for (JsonNode file : files) {
      List<Record> records = new ArrayList<>();
      for (JsonNode row : file.get("rows")) {
        records.add(record(table.schema().asStruct(), row));
      }
      append.appendFile(write(table, file.get("data-file").asText(), records));
    }
    append.commit();
  }

  /** One deletion vector for the given row positions of a live data file, in a row delta. */
  static void addDeletionVector(Table table, JsonNode dv) throws IOException {
    String tag = dv.get("data-file").asText();
    DataFile target = liveDataFile(table, tag);

    String location = table.location() + "/data/" + tag + "-deletes.puffin";
    BaseDVFileWriter writer =
        new BaseDVFileWriter(() -> table.io().newOutputFile(location), path -> null);
    try (BaseDVFileWriter open = writer) {
      for (JsonNode node : dv.get("positions")) {
        long pos = Long.parseLong(node.asText());
        if (pos < 0 || pos >= target.recordCount()) {
          throw new IllegalArgumentException("Position " + pos + " is not a row of " + tag);
        }
        open.delete(target.location(), pos, table.specs().get(target.specId()), target.partition());
      }
    }

    DeleteWriteResult result = writer.result();
    RowDelta delta = table.newRowDelta().validateDataFilesExist(result.referencedDataFiles());
    result.deleteFiles().forEach(delta::addDeletes);
    delta.commit();
  }

  /**
   * One Parquet position delete file for the given row positions of one or more data files, in a
   * row delta together with any data files it adds, so their deletes share its sequence number.
   */
  static void addPositionDeletes(Table table, JsonNode pd) throws IOException {
    if (((HasTableOperations) table).operations().current().formatVersion() != 2) {
      throw new IllegalArgumentException("Position delete files may be added to v2 tables only");
    }

    Map<String, DataFile> live = liveDataFiles(table);
    RowDelta delta = table.newRowDelta();
    for (DataFile added : addDataFiles(table, delta, pd)) {
      live.put(tag(added), added);
    }

    String file = pd.get("file").asText();
    String location = table.location() + "/data/" + file + ".parquet";
    PositionDeleteWriter<Record> writer =
        Parquet.writeDeletes(table.io().newOutputFile(location))
            .withSpec(table.spec())
            .metricsConfig(MetricsConfig.forPositionDelete(table))
            .overwrite()
            .buildPositionWriter();

    // The spec requires entries sorted by file_path, then pos. They are written in Input order, so
    // an Input that is not sorted is refused rather than reordered.
    PositionDelete<Record> entry = PositionDelete.create();
    String lastPath = null;
    long lastPos = -1;
    try (PositionDeleteWriter<Record> open = writer) {
      for (JsonNode node : pd.get("deletes")) {
        String tag = node.get("data-file").asText();
        DataFile target = live.get(tag);
        if (target == null) {
          throw new IllegalArgumentException("No live data file " + tag);
        }
        String path = target.location();
        for (JsonNode p : node.get("positions")) {
          long pos = Long.parseLong(p.asText());
          if (pos < 0 || pos >= target.recordCount()) {
            throw new IllegalArgumentException("Position " + pos + " is not a row of " + tag);
          }
          int order = lastPath == null ? 1 : path.compareTo(lastPath);
          if (order == 0 && pos == lastPos) {
            throw new IllegalArgumentException("Position " + pos + " of " + tag + " is repeated");
          }
          if (order < 0 || (order == 0 && pos < lastPos)) {
            throw new IllegalArgumentException("Deletes are not sorted by file_path, then pos");
          }
          open.write(entry.set(path, pos));
          lastPath = path;
          lastPos = pos;
        }
      }
    }

    // Java 1.11 never sets referenced_data_file on a position delete file. The spec allows it
    // when every delete is in one data file, so it is set then and left null otherwise.
    DeleteFile deletes = writer.toDeleteFile();
    CharSequenceSet referenced = writer.referencedDataFiles();
    if (referenced.size() == 1) {
      deletes =
          FileMetadata.deleteFileBuilder(table.spec())
              .copy(deletes)
              .withReferencedDataFile(referenced.iterator().next())
              .build();
    }
    delta.addDeletes(deletes).validateDataFilesExist(referenced).commit();
  }

  /**
   * One Parquet equality delete file matching on the given field IDs, in a row delta together with
   * any data files it adds. They share its sequence number, so the delete does not apply to them.
   */
  static void addEqualityDeletes(Table table, JsonNode ed) throws IOException {
    int formatVersion = ((HasTableOperations) table).operations().current().formatVersion();
    if (formatVersion != 2 && formatVersion != 3) {
      throw new IllegalArgumentException(
          "Equality delete files may be added to v2 and v3 tables only");
    }

    Set<Integer> ids = new LinkedHashSet<>();
    Set<String> keys = new HashSet<>();
    for (JsonNode node : ed.get("equality-ids")) {
      int id = node.intValue();
      // record() fills top-level fields only, so a nested ID would write its parent as null.
      Types.NestedField field = table.schema().asStruct().field(id);
      if (field == null) {
        throw new IllegalArgumentException("Equality field " + id + " is not a top-level column");
      }
      // The spec applies the identifier field rules, which allow no float or double columns.
      Type.TypeID type = field.type().typeId();
      if (!field.type().isPrimitiveType()
          || type == Type.TypeID.FLOAT
          || type == Type.TypeID.DOUBLE) {
        throw new IllegalArgumentException("Equality field " + id + " has type " + field.type());
      }
      ids.add(id);
      keys.add(String.valueOf(id));
    }
    Schema rowSchema = TypeUtil.select(table.schema(), ids);

    List<Record> records = new ArrayList<>();
    for (JsonNode row : ed.get("rows")) {
      Set<String> fields = new HashSet<>();
      row.fieldNames().forEachRemaining(fields::add);
      if (!fields.equals(keys)) {
        throw new IllegalArgumentException("Delete row " + row + " must hold exactly " + keys);
      }
      records.add(record(rowSchema.asStruct(), row));
    }

    // A delete may be written under a spec other than the table's current one.
    PartitionSpec spec = table.spec();
    if (ed.has("spec-id")) {
      spec = table.specs().get(ed.get("spec-id").intValue());
      if (spec == null) {
        throw new IllegalArgumentException("No partition spec " + ed.get("spec-id"));
      }
    }
    StructLike partition = partition(spec, ed.get("partition"));

    RowDelta delta = table.newRowDelta();
    addDataFiles(table, delta, ed);

    String file = ed.get("file").asText();
    String location = table.location() + "/data/" + file + ".parquet";
    EqualityDeleteWriter<Record> writer =
        Parquet.writeDeletes(table.io().newOutputFile(location))
            .createWriterFunc(GenericParquetWriter::create)
            .withSpec(spec)
            .withPartition(partition)
            .rowSchema(rowSchema)
            .equalityFieldIds(new ArrayList<>(ids))
            .buildEqualityWriter();
    try (EqualityDeleteWriter<Record> open = writer) {
      for (Record record : records) {
        open.write(record);
      }
    }
    delta.addDeletes(writer.toDeleteFile()).commit();
  }

  /**
   * A delete file's partition tuple, keyed by partition field name, in the internal form a data
   * file's PartitionKey holds. It must name exactly the spec's fields, and none if it is
   * unpartitioned.
   */
  static StructLike partition(PartitionSpec spec, JsonNode node) {
    Set<String> names = new HashSet<>();
    if (node != null) {
      node.fieldNames().forEachRemaining(names::add);
    }
    Types.StructType type = spec.partitionType();
    Set<String> expected = new HashSet<>();
    type.fields().forEach(field -> expected.add(field.name()));
    if (!names.equals(expected)) {
      throw new IllegalArgumentException(
          "Partition " + node + " must hold exactly " + expected + " for spec " + spec.specId());
    }
    if (!spec.isPartitioned()) {
      return null;
    }
    Record record = GenericRecord.create(type);
    for (Types.NestedField field : type.fields()) {
      record.setField(field.name(), value(field.type(), node.get(field.name())));
    }
    return new InternalRecordWrapper(type).wrap(record);
  }

  /** Writes the data files a row delta adds in the same commit, and adds them to it. */
  static List<DataFile> addDataFiles(Table table, RowDelta delta, JsonNode commit)
      throws IOException {
    List<DataFile> added = new ArrayList<>();
    if (commit.has("data-files")) {
      for (JsonNode file : commit.get("data-files")) {
        List<Record> records = new ArrayList<>();
        for (JsonNode row : file.get("rows")) {
          records.add(record(table.schema().asStruct(), row));
        }
        DataFile dataFile = write(table, file.get("data-file").asText(), records);
        delta.addRows(dataFile);
        added.add(dataFile);
      }
    }
    return added;
  }

  /** The current snapshot's live data files, by tag. */
  static Map<String, DataFile> liveDataFiles(Table table) throws IOException {
    Map<String, DataFile> live = new HashMap<>();
    try (CloseableIterable<FileScanTask> tasks = table.newScan().planFiles()) {
      for (FileScanTask task : tasks) {
        live.put(tag(task.file()), task.file());
      }
    }
    return live;
  }

  /** The Input's name for a data file, which write() puts at data/<tag>.parquet. */
  static String tag(DataFile file) {
    String location = file.location();
    String name = location.substring(location.lastIndexOf('/') + 1);
    return name.substring(0, name.length() - ".parquet".length());
  }

  /** One schema commit of add-column and update-default actions, with defaults as input values. */
  static void updateSchema(Table table, JsonNode updates) {
    UpdateSchema update = table.updateSchema();
    for (JsonNode u : updates) {
      String action = u.get("action").asText();
      String name = u.get("name").asText();
      switch (action) {
        case "add-column":
          Type type = Types.fromPrimitiveString(u.get("type").asText());
          Literal<?> initial = literal(type, u.get("initial-default"));
          if (u.get("required").asBoolean()) {
            update.addRequiredColumn(name, type, initial);
          } else {
            update.addColumn(name, type, initial);
          }
          break;
        case "update-default":
          Type current = update.apply().findType(name);
          if (current == null) {
            throw new IllegalArgumentException("Unknown column " + name);
          }
          update.updateColumnDefault(name, literal(current, u.get("write-default")));
          break;
        default:
          throw new IllegalArgumentException("Unknown schema update action " + action);
      }
    }
    update.commit();
    // A schema commit leaves the table's cached metadata stale, and finish() reads it.
    table.refresh();
  }

  /** One spec commit of add-field actions, each a transform of a source column. No snapshot. */
  static void updateSpec(Table table, JsonNode updates) {
    UpdatePartitionSpec update = table.updateSpec();
    for (JsonNode u : updates) {
      String action = u.get("action").asText();
      if (!action.equals("add-field")) {
        throw new IllegalArgumentException("Unknown spec update action " + action);
      }
      update.addField(
          u.get("name").asText(),
          Expressions.transform(
              u.get("source").asText(), Transforms.fromString(u.get("transform").asText())));
    }
    update.commit();
    // As for a schema commit, write() and finish() read the table's cached metadata.
    table.refresh();
  }

  static Literal<?> literal(Type type, JsonNode node) {
    Object value = value(type, node);
    return value == null ? null : Expressions.lit(value);
  }

  /** The live data file with the given tag, which must have no deletes. */
  static DataFile liveDataFile(Table table, String tag) throws IOException {
    DataFile target = null;
    try (CloseableIterable<FileScanTask> tasks = table.newScan().planFiles()) {
      for (FileScanTask task : tasks) {
        if (task.file().location().endsWith("/data/" + tag + ".parquet")) {
          if (!task.deletes().isEmpty()) {
            throw new IllegalArgumentException("Data file " + tag + " already has deletes");
          }
          target = task.file();
        }
      }
    }
    if (target == null) {
      throw new IllegalArgumentException("No live data file " + tag);
    }
    return target;
  }

  /**
   * Replaces a live data file with a new one in an overwrite. In a v3 table the new file's rows may
   * also carry the row lineage columns, {@code _row_id} and {@code _last_updated_sequence_number},
   * keyed by their reserved field IDs, so a row moved from the old file keeps its row ID. The file
   * is written with those columns only when a row carries one of them.
   */
  static void overwrite(Table table, JsonNode overwrite) throws IOException {
    DataFile replaced = liveDataFile(table, overwrite.get("replaces").asText());
    boolean lineage = false;
    for (JsonNode row : overwrite.get("rows")) {
      lineage |= row.has(ROW_ID_KEY) || row.has(SEQUENCE_KEY);
    }
    Schema schema = table.schema();
    if (lineage) {
      int formatVersion = ((HasTableOperations) table).operations().current().formatVersion();
      if (formatVersion < 3) {
        throw new IllegalArgumentException(
            "Row lineage columns need format version 3, not " + formatVersion);
      }
      schema =
          TypeUtil.join(
              schema,
              new Schema(MetadataColumns.ROW_ID, MetadataColumns.LAST_UPDATED_SEQUENCE_NUMBER));
    }
    List<Record> records = new ArrayList<>();
    for (JsonNode row : overwrite.get("rows")) {
      checkCopiedLineage(replaced, row);
      records.add(record(schema.asStruct(), row));
    }
    DataFile file = write(table, schema, overwrite.get("data-file").asText(), records);
    table.newOverwrite().deleteFile(replaced).addFile(file).commit();
  }

  static final String ROW_ID_KEY = String.valueOf(MetadataColumns.ROW_ID.fieldId());
  static final String SEQUENCE_KEY =
      String.valueOf(MetadataColumns.LAST_UPDATED_SEQUENCE_NUMBER.fieldId());

  /**
   * A row copied from the replaced file keeps one of the IDs that file was assigned and the file's
   * data sequence number. That holds when the replaced file takes its row lineage by inheritance,
   * as every file the generator appends does, so a mistyped Input value fails here rather than in a
   * consumer.
   */
  static void checkCopiedLineage(DataFile replaced, JsonNode row) {
    JsonNode rowId = row.get(ROW_ID_KEY);
    if (rowId != null && !rowId.isNull()) {
      long id = Long.parseLong(rowId.asText());
      long first = replaced.firstRowId();
      long last = first + replaced.recordCount() - 1;
      if (id < first || id > last) {
        throw new IllegalArgumentException(
            "_row_id " + id + " is not one of the replaced file's IDs, " + first + " to " + last);
      }
    }
    JsonNode sequence = row.get(SEQUENCE_KEY);
    if (sequence != null && !sequence.isNull()) {
      long seq = Long.parseLong(sequence.asText());
      if (seq != replaced.dataSequenceNumber()) {
        throw new IllegalArgumentException(
            "_last_updated_sequence_number " + seq
                + " is not the replaced file's data sequence number, "
                + replaced.dataSequenceNumber());
      }
    }
  }

  static DataFile write(Table table, String tag, List<Record> records) throws IOException {
    return write(table, table.schema(), tag, records);
  }

  /** A data file belongs to one partition, so every record shares the first record's value. */
  static DataFile write(Table table, Schema schema, String tag, List<Record> records)
      throws IOException {
    StructLike partition = null;
    if (table.spec().isPartitioned()) {
      InternalRecordWrapper wrapper = new InternalRecordWrapper(table.schema().asStruct());
      PartitionKey key = new PartitionKey(table.spec(), table.schema());
      key.partition(wrapper.wrap(records.get(0)));
      for (Record record : records) {
        PartitionKey other = new PartitionKey(table.spec(), table.schema());
        other.partition(wrapper.wrap(record));
        if (!other.equals(key)) {
          throw new IllegalArgumentException(
              "Data file " + tag + " holds rows from more than one partition");
        }
      }
      partition = key;
    }

    OutputFile out = table.io().newOutputFile(table.location() + "/data/" + tag + ".parquet");
    DataWriter<Record> writer =
        Parquet.writeData(out)
            .schema(schema)
            .createWriterFunc(GenericParquetWriter::create)
            .withSpec(table.spec())
            .withPartition(partition)
            .build();

    try (DataWriter<Record> open = writer) {
      for (Record record : records) {
        open.write(record);
      }
    }
    return writer.toDataFile();
  }

  // input values, in the spec's single-value JSON keyed by field id, with long values as strings
  // and binary and fixed values as uppercase hex

  static Record record(Types.StructType struct, JsonNode node) {
    Record record = GenericRecord.create(struct);
    for (Types.NestedField field : struct.fields()) {
      record.setField(field.name(), value(field.type(), node.get(String.valueOf(field.fieldId()))));
    }
    return record;
  }

  static Object value(Type type, JsonNode node) {
    if (node == null || node.isNull()) {
      return null;
    }
    switch (type.typeId()) {
      case BOOLEAN:
        return node.booleanValue();
      case LONG:
        return Long.parseLong(node.asText());
      case INTEGER:
        return node.intValue();
      case FLOAT:
        return node.floatValue();
      case DOUBLE:
        return node.doubleValue();
      case DECIMAL:
        BigDecimal decimal = new BigDecimal(node.textValue());
        if (decimal.scale() != ((Types.DecimalType) type).scale()) {
          throw new IllegalArgumentException("Value " + node + " is not of type " + type);
        }
        return decimal;
      case DATE:
        return LocalDate.parse(node.textValue());
      case TIME:
        return LocalTime.parse(node.textValue());
      case TIMESTAMP:
        if (((Types.TimestampType) type).shouldAdjustToUTC()) {
          return OffsetDateTime.parse(node.textValue());
        }
        return LocalDateTime.parse(node.textValue());
      case STRING:
        return node.textValue();
      case UUID:
        return UUID.fromString(node.textValue());
      case FIXED:
        byte[] fixed = hex(node.textValue());
        if (fixed.length != ((Types.FixedType) type).length()) {
          throw new IllegalArgumentException("Value " + node + " is not of type " + type);
        }
        return fixed;
      case BINARY:
        return ByteBuffer.wrap(hex(node.textValue()));
      case STRUCT:
        return record(type.asStructType(), node);
      case LIST:
        List<Object> list = new ArrayList<>();
        for (JsonNode element : node) {
          list.add(value(type.asListType().elementType(), element));
        }
        return list;
      case MAP:
        Map<Object, Object> map = new LinkedHashMap<>();
        JsonNode keys = node.get("keys");
        JsonNode values = node.get("values");
        for (int i = 0; i < keys.size(); i += 1) {
          map.put(
              value(type.asMapType().keyType(), keys.get(i)),
              value(type.asMapType().valueType(), values.get(i)));
        }
        return map;
      case VARIANT:
        return variant(node);
      default:
        break;
    }
    throw new UnsupportedOperationException("No input conversion for type " + type);
  }

  /** Uppercase hex, the form CONTRIBUTING.md gives for binary values. */
  static byte[] hex(String text) {
    if (text.length() % 2 != 0 || !text.matches("[0-9A-F]*")) {
      throw new IllegalArgumentException("Not uppercase hex: \"" + text + "\"");
    }
    byte[] bytes = new byte[text.length() / 2];
    for (int i = 0; i < bytes.length; i += 1) {
      bytes[i] = (byte) Integer.parseInt(text.substring(2 * i, 2 * i + 2), 16);
    }
    return bytes;
  }

  // variant values, in the tagged form reference-tables/README.md describes: each node is a JSON object
  // with one key, the node's type, whose value is the node's value

  /** One variant value with its own metadata, whose dictionary holds every field name in it. */
  static Variant variant(JsonNode node) {
    Set<String> names = new TreeSet<>();
    fieldNames(node, names);
    VariantMetadata metadata = Variants.metadata(names);
    return Variant.of(metadata, variantValue(metadata, node));
  }

  static void fieldNames(JsonNode node, Set<String> names) {
    String tag = tag(node);
    JsonNode value = node.get(tag);
    if (tag.equals("object")) {
      value.fieldNames().forEachRemaining(names::add);
      value.elements().forEachRemaining(child -> fieldNames(child, names));
    } else if (tag.equals("array")) {
      value.elements().forEachRemaining(child -> fieldNames(child, names));
    }
  }

  static String tag(JsonNode node) {
    if (node == null || !node.isObject() || node.size() != 1) {
      throw new IllegalArgumentException("A variant node is an object with one key: " + node);
    }
    return node.fieldNames().next();
  }

  static VariantValue variantValue(VariantMetadata metadata, JsonNode node) {
    String tag = tag(node);
    JsonNode value = node.get(tag);
    switch (tag) {
      case "object":
        check(value.isObject(), tag, value);
        ShreddedObject object = Variants.object(metadata);
        value
            .fields()
            .forEachRemaining(e -> object.put(e.getKey(), variantValue(metadata, e.getValue())));
        return object;
      case "array":
        check(value.isArray(), tag, value);
        ValueArray array = Variants.array();
        value.elements().forEachRemaining(e -> array.add(variantValue(metadata, e)));
        return array;
      case "null":
        check(value.isNull(), tag, value);
        return Variants.ofNull();
      case "boolean":
        check(value.isBoolean(), tag, value);
        return Variants.of(value.booleanValue());
      case "int8":
        return Variants.of((byte) integer(tag, value, Byte.MIN_VALUE, Byte.MAX_VALUE));
      case "int16":
        return Variants.of((short) integer(tag, value, Short.MIN_VALUE, Short.MAX_VALUE));
      case "int32":
        return Variants.of(integer(tag, value, Integer.MIN_VALUE, Integer.MAX_VALUE));
      case "int64":
        return Variants.of(Long.parseLong(text(tag, value, "0|-?[1-9]\\d*")));
      case "float":
        check(
            value.isNumber()
                && Float.isFinite(value.floatValue())
                && (double) value.floatValue() == value.doubleValue(),
            tag,
            value);
        return Variants.of(value.floatValue());
      case "double":
        check(value.isNumber() && Double.isFinite(value.doubleValue()), tag, value);
        return Variants.of(value.doubleValue());
      case "decimal4":
      case "decimal8":
      case "decimal16":
        BigDecimal decimal = new BigDecimal(text(tag, value, "-?\\d+(\\.\\d+)?"));
        check(decimal.precision() <= 38 && decimal.scale() <= 38, tag, value);
        VariantValue number = Variants.of(decimal);
        check(number.type() == PhysicalType.valueOf(tag.toUpperCase(Locale.ROOT)), tag, value);
        return number;
      case "date":
        return Variants.ofIsoDate(text(tag, value, "\\d{4}-\\d{2}-\\d{2}"));
      case "time":
        return Variants.ofIsoTime(text(tag, value, TIME + "\\.\\d{6}"));
      case "timestamptz":
        return Variants.ofIsoTimestamptz(text(tag, value, DATE_TIME + "\\.\\d{6}\\+00:00"));
      case "timestamp":
        return Variants.ofIsoTimestampntz(text(tag, value, DATE_TIME + "\\.\\d{6}"));
      case "timestamptz_ns":
        return Variants.ofIsoTimestamptzNanos(
            text(tag, value, DATE_TIME + "\\.\\d{9}\\+00:00"));
      case "timestamp_ns":
        return Variants.ofIsoTimestampntzNanos(text(tag, value, DATE_TIME + "\\.\\d{9}"));
      case "binary":
        return Variants.of(ByteBuffer.wrap(hex(text(tag, value, "([0-9A-F]{2})*"))));
      case "string":
        check(value.isTextual(), tag, value);
        return Variants.of(value.textValue());
      case "uuid":
        return Variants.ofUUID(
            text(tag, value, "[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"));
      default:
        throw new IllegalArgumentException("Unknown variant type " + tag);
    }
  }

  static final String TIME = "\\d{2}:\\d{2}:\\d{2}";
  static final String DATE_TIME = "\\d{4}-\\d{2}-\\d{2}T" + TIME;

  static void check(boolean ok, String tag, JsonNode value) {
    if (!ok) {
      throw new IllegalArgumentException("Not a valid " + tag + " value: " + value);
    }
  }

  static int integer(String tag, JsonNode value, long min, long max) {
    check(
        value.isIntegralNumber()
            && value.canConvertToLong()
            && value.longValue() >= min
            && value.longValue() <= max,
        tag,
        value);
    return value.intValue();
  }

  static String text(String tag, JsonNode value, String pattern) {
    check(value.isTextual() && value.textValue().matches(pattern), tag, value);
    return value.textValue();
  }

  // post-processing

  /** Per table, in generation order, for the index. */
  static final Map<String, String[]> entries = new LinkedHashMap<>();

  /**
   * Keeps only the current metadata.json and removes what is not an Iceberg artifact: the .crc
   * sidecars Hadoop's local filesystem writes, and version-hint.text, a Hadoop convention that
   * iceberg-rust and iceberg-go do not read.
   */
  static void finish(Table table, String name, String description) throws IOException {
    Path root = Paths.get(LOCAL_ROOT, name);
    Path metadata = root.resolve("metadata");
    int current =
        Integer.parseInt(
            new String(Files.readAllBytes(metadata.resolve("version-hint.text"))).trim());
    try (Stream<Path> files = Files.list(metadata)) {
      for (Path p : files.toArray(Path[]::new)) {
        String fn = p.getFileName().toString();
        if (fn.endsWith(".metadata.json") && !fn.equals("v" + current + ".metadata.json")) {
          Files.delete(p);
        }
      }
    }
    try (Stream<Path> all = Files.walk(root)) {
      for (Path p : all.toArray(Path[]::new)) {
        if (p.getFileName().toString().endsWith(".crc")) {
          Files.delete(p);
        }
      }
    }
    Files.delete(metadata.resolve("version-hint.text"));
    int formatVersion = ((HasTableOperations) table).operations().current().formatVersion();
    entries.put(
        name,
        new String[] {
          String.valueOf(formatVersion),
          "Iceberg Java " + IcebergBuild.version(),
          "parquet",
          name + "/metadata/v" + current + ".metadata.json",
          description
        });
    System.out.printf(
        "  %-22s v%d  snapshots=%d%n", name, formatVersion, size(table.snapshots()));
  }

  static String indexEntries() {
    StringBuilder json = new StringBuilder();
    int i = 0;
    for (Map.Entry<String, String[]> e : entries.entrySet()) {
      String[] v = e.getValue();
      json.append("    {\n")
          .append("      \"name\": \"").append(e.getKey()).append("\",\n")
          .append("      \"format-version\": ").append(v[0]).append(",\n")
          .append("      \"written-by\": \"").append(v[1]).append("\",\n")
          .append("      \"data-file-format\": \"").append(v[2]).append("\",\n")
          .append("      \"metadata\": \"").append(v[3]).append("\",\n")
          .append("      \"description\": \"").append(v[4]).append("\"\n")
          .append("    }").append(++i < entries.size() ? ",\n" : "\n");
    }
    return json.toString();
  }

  static int size(Iterable<?> iterable) {
    int n = 0;
    for (Object ignored : iterable) {
      n += 1;
    }
    return n;
  }

  static void deleteRecursively(Path path) throws IOException {
    try (Stream<Path> walk = Files.walk(path)) {
      walk.sorted(Comparator.reverseOrder()).map(Path::toFile).forEach(File::delete);
    }
  }
}
