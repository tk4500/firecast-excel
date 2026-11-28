-- Parser e gerador de Excel XML Spreadsheet 2003 (SpreadsheetML .xml)
local SLAXML = require("slaxdom.dlua");

SpreadsheetExcelXML = {};

local function xmlEscape(s)
    if s == nil then return ""; end;
    return (tostring(s):gsub("&", "&amp;"):gsub("<", "&lt;"):gsub(">", "&gt;"):gsub('"', "&quot;"):gsub("'", "&apos;"));
end;

local function getAttr(el, key)
    if el == nil or el.attr == nil then return nil; end;
    return el.attr[key] or el.attr["ss:" .. key];
end;

local function getTextContent(el)
    if el == nil or el.kids == nil then return ""; end;
    local parts = {};
    for _, k in ipairs(el.kids) do
        if k.type == "text" and k.value ~= nil then
            table.insert(parts, k.value);
        elseif k.type == "element" then
            table.insert(parts, getTextContent(k));
        end;
    end;
    return table.concat(parts);
end;

--- Faz o parse de um arquivo Excel XML 2003 e retorna lista de abas { name, cells, maxRow, maxCol }.
function SpreadsheetExcelXML.parse(xmlText)
    if type(xmlText) ~= "string" or xmlText == "" then
        return {};
    end;

    local ok, doc = pcall(function() return SLAXML:dom(xmlText); end);
    if not ok or doc == nil or doc.root == nil then
        error("XML invalido ou nao suportado.");
    end;

    local parsedTabs = {};

    for _, ws in ipairs(doc.root.el or {}) do
        if ws.name == "Worksheet" then
            local tabName = getAttr(ws, "Name") or ("Planilha" .. tostring(#parsedTabs + 1));
            local cells = {};
            local maxRow, maxCol = 0, 0;

            for _, tbl in ipairs(ws.el or {}) do
                if tbl.name == "Table" then
                    local curRow = 0;
                    for _, rowEl in ipairs(tbl.el or {}) do
                        if rowEl.name == "Row" then
                            local rIdx = tonumber(getAttr(rowEl, "Index"));
                            curRow = rIdx or (curRow + 1);
                            if curRow > maxRow then maxRow = curRow; end;

                            local curCol = 0;
                            for _, cellEl in ipairs(rowEl.el or {}) do
                                if cellEl.name == "Cell" then
                                    local cIdx = tonumber(getAttr(cellEl, "Index"));
                                    curCol = cIdx or (curCol + 1);
                                    if curCol > maxCol then maxCol = curCol; end;

                                    local formula = getAttr(cellEl, "Formula");
                                    local valText = "";
                                    for _, dataEl in ipairs(cellEl.el or {}) do
                                        if dataEl.name == "Data" then
                                            valText = getTextContent(dataEl);
                                            break;
                                        end;
                                    end;

                                    local finalVal = (formula ~= nil and formula ~= "") and formula or valText;
                                    -- Converte R1C1 simples se vier com "=" sem R1C1, ou mantem texto
                                    if finalVal ~= nil and finalVal ~= "" then
                                        cells[curRow] = cells[curRow] or {};
                                        cells[curRow][curCol] = finalVal;
                                    end;
                                end;
                            end;
                        end;
                    end;
                end;
            end;

            table.insert(parsedTabs, {
                name = tabName,
                cells = cells,
                maxRow = math.max(1, maxRow),
                maxCol = math.max(1, maxCol)
            });
        end;
    end;

    return parsedTabs;
end;

--- Gera um documento Excel XML 2003 (SpreadsheetML) com todas as abas.
function SpreadsheetExcelXML.serialize(tabs, getEvalFn)
    local out = {
        '<?xml version="1.0" encoding="UTF-8"?>',
        '<?mso-application progid="Excel.Sheet"?>',
        '<Workbook xmlns="urn:schemas-microsoft-com:office:spreadsheet"',
        ' xmlns:o="urn:schemas-microsoft-com:office:office"',
        ' xmlns:x="urn:schemas-microsoft-com:office:excel"',
        ' xmlns:ss="urn:schemas-microsoft-com:office:spreadsheet">'
    };

    for tIdx = 1, #tabs do
        local tab = tabs[tIdx];
        local tabName = xmlEscape(tab.name or ("Planilha" .. tIdx));
        table.insert(out, string.format('  <Worksheet ss:Name="%s">', tabName));
        table.insert(out, '    <Table>');

        local maxR = tab.maxRow or 1;
        local maxC = tab.maxCol or 1;

        for r = 1, maxR do
            local rowCells = tab.cells and tab.cells[r];
            if rowCells ~= nil and next(rowCells) ~= nil then
                table.insert(out, string.format('      <Row ss:Index="%d">', r));
                for c = 1, maxC do
                    local raw = rowCells[c];
                    if raw ~= nil and raw ~= "" then
                        local sRaw = tostring(raw);
                        local evalVal = getEvalFn and getEvalFn(r, c, tab.name) or sRaw;
                        local isFormula = (sRaw:sub(1, 1) == "=");
                        local num = tonumber((tostring(evalVal):gsub(",", ".")));
                        local dataType = (num ~= nil) and "Number" or "String";
                        local dataText = (num ~= nil) and tostring(num) or xmlEscape(evalVal);

                        if isFormula then
                            table.insert(out, string.format(
                                '        <Cell ss:Index="%d" ss:Formula="%s"><Data ss:Type="%s">%s</Data></Cell>',
                                c, xmlEscape(sRaw), dataType, dataText
                            ));
                        else
                            table.insert(out, string.format(
                                '        <Cell ss:Index="%d"><Data ss:Type="%s">%s</Data></Cell>',
                                c, dataType, dataText
                            ));
                        end;
                    end;
                end;
                table.insert(out, '      </Row>');
            end;
        end;

        table.insert(out, '    </Table>');
        table.insert(out, '  </Worksheet>');
    end;

    table.insert(out, '</Workbook>');
    return table.concat(out, "\r\n");
end;

return SpreadsheetExcelXML;
