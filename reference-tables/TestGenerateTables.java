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
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.stream.Collectors;
import org.apache.hadoop.conf.Configuration;
import org.apache.iceberg.DataFile;
import org.apache.iceberg.Schema;
import org.apache.iceberg.SchemaParser;
import org.apache.iceberg.Table;
import org.apache.iceberg.hadoop.HadoopTables;
import org.apache.iceberg.util.JsonUtil;
import org.apache.parquet.example.data.simple.SimpleGroupFactory;
import org.apache.parquet.hadoop.ParquetFileReader;
import org.apache.parquet.hadoop.util.HadoopInputFile;
import org.apache.parquet.schema.GroupType;
import org.apache.parquet.schema.MessageType;

/**
 * Run from reference-tables with the classpath of GenerateTables plus
 * org.apache.hadoop:hadoop-mapreduce-client-core 3.4.1, which Parquet's file reader needs.
 */
public class TestGenerateTables {
  public static void main(String[] args) throws IOException {
    JsonNode input =
        GenerateTables.readInput(Paths.get("v2/partial-field-ids-parquet-data/README.md"));
    JsonNode commit = input.get("commits").get(0);
    Schema schema = SchemaParser.fromJson(commit.get("file-schema"));
    MessageType message = GenerateTables.fileMessage(schema, commit.get("without-field-ids"));
    if (message.getType("code").getId() != null
        || message.getType("c1").getId().intValue() != 1
        || message.getType("c3", "c6").getId().intValue() != 6) {
      throw new AssertionError("Only code should lose its ID");
    }

    for (String invalid : new String[] {"4", "[\"4\"]", "[4.0]", "[8]", "[6]", "[3]"}) {
      JsonNode ids = JsonUtil.mapper().readTree(invalid);
      expectFailure("without-field-ids", () -> GenerateTables.fileMessage(schema, ids));
    }

    SimpleGroupFactory groups = new SimpleGroupFactory(message);
    for (JsonNode row : commit.get("rows")) {
      fill(groups, schema, row);
    }
    JsonNode missing = JsonUtil.mapper().readTree("{}");
    JsonNode explicitNull = JsonUtil.mapper().readTree("{\"1\":null}");
    JsonNode nested = JsonUtil.mapper().readTree("{\"1\":\"1\",\"3\":{\"7\":1.0}}");
    expectFailure("c1", () -> fill(groups, schema, missing));
    expectFailure("c1", () -> fill(groups, schema, explicitNull));
    expectFailure("c6", () -> fill(groups, schema, nested));

    writtenFileKeepsIds(input, commit);
  }

  static void writtenFileKeepsIds(JsonNode input, JsonNode commit) throws IOException {
    Path dir = Files.createTempDirectory("partial-field-ids");
    try {
      Table table =
          new HadoopTables(new Configuration())
              .create(
                  SchemaParser.fromJson(input.get("schema")), dir.resolve("table").toString());
      DataFile file = GenerateTables.writeWithFileSchema(table, commit);
      try (ParquetFileReader reader =
          ParquetFileReader.open(
              HadoopInputFile.fromPath(
                  new org.apache.hadoop.fs.Path(file.location()), new Configuration()))) {
        MessageType written = reader.getFooter().getFileMetaData().getSchema();
        String ids = fieldIds(written);
        if (!ids.equals("code:null c1:1 c3:3[c7:7 c6:6] c2:2")) {
          throw new AssertionError("Unexpected field IDs in the written file: " + ids);
        }
      }
    } finally {
      GenerateTables.deleteRecursively(dir);
    }
  }

  static String fieldIds(GroupType group) {
    return group.getFields().stream()
        .map(
            field ->
                field.getName()
                    + ":"
                    + (field.getId() == null ? "null" : field.getId().intValue())
                    + (field.isPrimitive() ? "" : "[" + fieldIds(field.asGroupType()) + "]"))
        .collect(Collectors.joining(" "));
  }

  static void fill(SimpleGroupFactory groups, Schema schema, JsonNode row) {
    GenerateTables.fill(
        groups.newGroup(), schema.asStruct(), GenerateTables.record(schema.asStruct(), row));
  }

  static void expectFailure(String detail, Runnable action) {
    try {
      action.run();
    } catch (IllegalArgumentException e) {
      if (e.getMessage().contains(detail)) {
        return;
      }
      throw e;
    }
    throw new AssertionError("Expected validation failure for " + detail);
  }
}
