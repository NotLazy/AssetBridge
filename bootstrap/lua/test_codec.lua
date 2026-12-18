local R=require('registry_codec')
local J=require('json')
local tags={
 {'PrimaryAssetType',{3,'Item'}},{'PrimaryAssetName',{3,'DA_Test_12'}},
 {'Narrow',{0,'Hello'}},{'Wide',{1,string.pack('<I2I2',0x4e2d,0x6587)}},
 {'Numberless',{2,'Unnumbered'}},{'Numbered_2',{3,'Value_17'}},
 {'Export0',{4,{'/Script/Engine','Texture2D','Icon','/Game/Test/Icon'}}},
 {'Export1',{5,{'/Script/Engine','Texture2D','Icon_7','/Game/Test/Icon_7'}}},
 {'Localized',{6,'NSLOCTEXT("Example", "Key", "Test")'}}
}
local e={type='Item',id='Item:DA_Test_12',path='/Game/Test/DA_Test_12.DA_Test_12',
 package='/Game/Test/DA_Test_12',package_path='/Game/Test',object='DA_Test_12',
 class_package='/Script/Voyage',class_name='VoyageItem',tags=tags,
 bundles={{name='Client_2',paths={{'/Game/Test/Other_7','Other_7','Part:Child'}}}},chunks={0,2},flags=0x80000200}
for _,v in ipairs({22,24}) do
 local data=R.write({e},v)
 local decoded=R.read(data)
 assert(#decoded==1 and decoded[1].id==e.id and decoded[1].path==e.path)
 local function equal(a,b)
  if type(a)~=type(b) then return false end
  if type(a)~='table' then return a==b end
  for k,v in pairs(a) do if not equal(v,b[k]) then return false end end
  for k in pairs(b) do if a[k]==nil then return false end end
  return true
 end
 for _,field in ipairs({'tags','bundles','chunks','flags'}) do assert(equal(decoded[1][field],e[field]),field..' not preserved: '..J.encode(decoded[1][field])..' versus '..J.encode(e[field])) end
 assert(R.write(decoded,v)==data,'Round trip not byte identical')
 for _,n in ipairs({0,16,23,40,#data-16,#data-1}) do assert(not pcall(R.read,data:sub(1,n)),'Truncation accepted') end
end
return true
