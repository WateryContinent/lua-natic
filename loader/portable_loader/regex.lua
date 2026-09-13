-- Pure Lua byte-oriented regular expressions for Lovely's source-code patches.
-- Supports captures, alternation, classes, quantifiers, anchors and scoped flags.
-- Unsupported constructs fail explicitly; Lua patterns are never used as regex.
local M={}
local function copy(t) local n={} for k,v in pairs(t) do n[k]=v end return n end
function M.compile(source, options)
    local p, groups, names = 1, 0, {}
    local flags={m=true,s=false,i=false,x=options and options.verbose or false,U=false}
    local function fail(msg) error('Regex '..string.format('%q',source)..' at '..p..': '..msg,0) end
    local function skip()
        if not flags.x then return end
        while true do
            while source:sub(p,p):match('%s') do p=p+1 end
            if source:sub(p,p)=='#' then p=(source:find('\n',p,true) or #source)+1 else return end
        end
    end
    local function escaped()
        local c=source:sub(p,p); p=p+1
        local cls={d='%d',D='%D',w='%w_',W='%w_',s='%s',S='%S'}
        if cls[c] then return {kind='class',test=function(ch)
            if c=='w' then return ch:match('[%w_]')~=nil end
            if c=='W' then return ch:match('[%w_]')==nil end
            return ch:match(cls[c])~=nil
        end} end
        local escapes={n='\n',r='\r',t='\t',f='\f',a='\a',v='\v'}
        if escapes[c] then return {kind='literal',text=escapes[c],ignore=flags.i} end
        if c=='b' or c=='B' or c=='A' or c=='z' then return {kind='anchor',mode=c} end
        if c=='x' then
            local hex=source:sub(p,p+1)
            if not hex:match('^%x%x$') then fail('expected two hex digits') end
            p=p+2; return {kind='literal',text=string.char(tonumber(hex,16)),ignore=flags.i}
        end
        if c:match('[%w]') then fail('unsupported escape \\'..c) end
        return {kind='literal',text=c,ignore=flags.i}
    end
    local expression
    local function atom()
        skip()
        local c=source:sub(p,p); p=p+1
        if c=='\\' then return escaped() end
        if c=='.' then return {kind='class',test=function(ch) return ch~='\n' end,dot=flags.s} end
        if c=='^' or c=='$' then return {kind='anchor',mode=c,multi=flags.m} end
        if c=='[' then
            local negate=source:sub(p,p)=='^'; if negate then p=p+1 end
            local tests={}
            local function member()
                local ch=source:sub(p,p); p=p+1
                if ch=='\\' then return escaped() end
                if ch=='' then fail('unterminated class') end
                return {kind='literal',text=ch,ignore=flags.i}
            end
            while source:sub(p,p)~=']' do
                local a=member()
                if source:sub(p,p)=='-' and source:sub(p+1,p+1)~=']' then
                    p=p+1; local b=member()
                    if a.kind~='literal' or b.kind~='literal' then fail('invalid character range') end
                    tests[#tests+1]={lo=a.text:byte(),hi=b.text:byte()}
                else tests[#tests+1]=a end
            end
            p=p+1; local ignore=flags.i
            return {kind='class',test=function(ch)
                local hit=false
                for _,t in ipairs(tests) do
                    if t.lo then
                        local b=ch:byte(); hit=b>=t.lo and b<=t.hi
                        if ignore and not hit then local lower=ch:lower():byte(); hit=lower>=t.lo and lower<=t.hi end
                    elseif t.kind=='class' then hit=t.test(ch)
                    else hit=ignore and ch:lower()==t.text:lower() or ch==t.text end
                    if hit then break end
                end
                return hit~=negate
            end}
        end
        if c=='(' then
            local previous=copy(flags)
            local capture=true; local name
            if source:sub(p,p)=='?' then
                p=p+1
                local rest=source:sub(p)
                if rest:sub(1,1)==':' then capture=false; p=p+1
                elseif rest:sub(1,1)=='<' or rest:sub(1,2)=='P<' then
                    p=p+(rest:sub(1,1)=='<' and 1 or 2)
                    name=source:match('^([%w_]+)>',p)
                    if not name then fail('invalid named capture') end
                    p=p+#name+1
                else
                    capture=false; local negative=false; local any=false
                    while true do
                        local f=source:sub(p,p)
                        if f=='-' then negative=true; p=p+1
                        elseif f:match('[imsxU]') and f~='' then flags[f]=not negative; p=p+1; any=true
                        else break end
                    end
                    if not any then fail('unsupported group construct') end
                    if source:sub(p,p)==')' then p=p+1; return {kind='empty'} end
                    if source:sub(p,p)~=':' then fail('expected flag group delimiter') end
                    p=p+1
                end
            end
            local id
            if capture then groups=groups+1; id=groups; if name then names[name]=id end end
            local child=expression()
            if source:sub(p,p)~=')' then fail('unclosed group') end
            p=p+1; flags=previous
            return capture and {kind='capture',id=id,child=child} or child
        end
        if c=='' then fail('unexpected end') end
        if c:match('[*+?{]') then fail('unexpected quantifier '..c) end
        return {kind='literal',text=c,ignore=flags.i}
    end
    local function sequence()
        local list={}
        while true do
            skip(); local c=source:sub(p,p)
            if c=='' or c==')' or c=='|' then break end
            local node=atom(); skip(); c=source:sub(p,p)
            local lo,hi
            if c=='*' then lo=0; hi=math.huge; p=p+1
            elseif c=='+' then lo=1; hi=math.huge; p=p+1
            elseif c=='?' then lo=0; hi=1; p=p+1
            elseif c=='{' then
                local text,a,b=source:match('^(%{(%d+),(%d*)%})',p)
                if text then lo=tonumber(a); hi=b=='' and math.huge or tonumber(b)
                else text,a=source:match('^(%{(%d+)%})',p); if text then lo=tonumber(a); hi=lo end end
                if not text then fail('invalid repetition') end
                p=p+#text
            end
            if lo then
                local lazy=flags.U
                if source:sub(p,p)=='?' then lazy=not lazy; p=p+1 end
                node={kind='repeat',child=node,lo=lo,hi=hi,lazy=lazy}
            end
            local last=list[#list]
            if last and last.kind=='literal' and node.kind=='literal' and last.ignore==node.ignore then last.text=last.text..node.text
            else list[#list+1]=node end
        end
        return {kind='sequence',list=list}
    end
    expression=function()
        local list={sequence()}
        while source:sub(p,p)=='|' do p=p+1; list[#list+1]=sequence() end
        return #list==1 and list[1] or {kind='alternate',list=list}
    end
    local tree=expression()
    if p<=#source then fail('unexpected closing delimiter') end
    local prefix, hint = {}, nil
    local function collect(node)
        if node.kind=='sequence' then
            for _,child in ipairs(node.list) do if not collect(child) then return false end end
            return true
        elseif node.kind=='capture' then return collect(node.child)
        elseif node.kind=='empty' then return true
        elseif node.kind=='repeat' and node.lo==0 and node.child.kind=='class' then prefix[#prefix+1]=node; return true
        elseif node.kind=='literal' and not node.ignore then hint=node.text; return false end
        return false
    end
    collect(tree)
    return {tree=tree,names=names,source=source,prefix=prefix,hint=hint}

end
function M.find(re,s,start)
    local steps=0
    local match
    local function simple(node,pos)
        if node.kind=='literal' then
            local text=s:sub(pos,pos+#node.text-1)
            if node.ignore then text=text:lower() end
            if text==(node.ignore and node.text:lower() or node.text) then return pos+#node.text end
        elseif node.kind=='class' and pos<=#s and (node.dot or node.test(s:sub(pos,pos))) then return pos+1 end
    end
    match=function(node,pos,caps,cont)
        steps=steps+1
        if steps>10000000 then error('Regex work limit exceeded: '..re.source,0) end
        local kind=node.kind
        if kind=='literal' or kind=='class' then local nextpos=simple(node,pos); if nextpos then return cont(nextpos,caps) end
        elseif kind=='empty' then return cont(pos,caps)
        elseif kind=='anchor' then
            local mode=node.mode; local ok=false
            if mode=='^' then ok=pos==1 or node.multi and s:sub(pos-1,pos-1)=='\n'
            elseif mode=='$' then ok=pos==#s+1 or node.multi and (s:sub(pos,pos)=='\n' or s:sub(pos,pos+1)=='\r\n')
            elseif mode=='A' then ok=pos==1 elseif mode=='z' then ok=pos==#s+1
            else
                local left=s:sub(pos-1,pos-1):match('[%w_]')~=nil
                local right=s:sub(pos,pos):match('[%w_]')~=nil
                ok=(left~=right)==(mode=='b')
            end
            if ok then return cont(pos,caps) end
        elseif kind=='sequence' then
            local function walk(i,at,cs)
                if i>#node.list then return cont(at,cs) end
                return match(node.list[i],at,cs,function(to,newcs) return walk(i+1,to,newcs) end)
            end
            return walk(1,pos,caps)
        elseif kind=='alternate' then
            for _,child in ipairs(node.list) do local a,b=match(child,pos,caps,cont); if a then return a,b end end
        elseif kind=='capture' then
            return match(node.child,pos,caps,function(to,cs)
                cs=copy(cs); cs[node.id]={pos,to}; return cont(to,cs)
            end)
        elseif kind=='repeat' then
            if node.child.kind=='literal' or node.child.kind=='class' then
                local positions={pos}; local at=pos
                for _=1,math.min(node.hi,#s+1) do
                    local to=simple(node.child,at); if not to or to==at then break end
                    positions[#positions+1]=to; at=to
                end
                local count=#positions-1
                if node.lazy then
                    for n=node.lo,count do local a,b=cont(positions[n+1],caps); if a then return a,b end end
                else
                    for n=count,node.lo,-1 do local a,b=cont(positions[n+1],caps); if a then return a,b end end
                end
            else
                local function repeat_at(n,at,cs)
                    if node.lazy and n>=node.lo then local a,b=cont(at,cs); if a then return a,b end end
                    if n<node.hi then
                        local a,b=match(node.child,at,cs,function(to,newcs)
                            if to==at then if n+1>=node.lo then return cont(to,newcs) end; return end
                            return repeat_at(n+1,to,newcs)
                        end)
                        if a then return a,b end
                    end
                    if not node.lazy and n>=node.lo then return cont(at,cs) end
                end
                return repeat_at(0,pos,caps)
            end
        end
    end
    local first=re.tree.kind=='sequence' and re.tree.list[1]
    local pos=start or 1
    local hintpos=start or 1
    while pos<=#s+1 do
        if re.hint then
            local at=s:find(re.hint,hintpos,true); if not at then return nil end
            hintpos=at+1; pos=at
            for i=#re.prefix,1,-1 do
                local node=re.prefix[i]; local n=0
                while pos>(start or 1) and n<node.hi and (node.child.dot or node.child.test(s:sub(pos-1,pos-1))) do pos=pos-1; n=n+1 end
            end
        end
        if first and first.kind=='literal' and not first.ignore then
            pos=s:find(first.text,pos,true); if not pos then return nil end
        end
        local finish,caps=match(re.tree,pos,{},function(at,cs) return at,cs end)
        if finish then
            caps[0]={pos,finish}
            for name,id in pairs(re.names) do caps[name]=caps[id] end
            return pos,finish,caps
        end
        if first and first.kind=='anchor' and first.mode=='^' then
            local nl=s:find('\n',pos,true); if not nl then return nil end; pos=nl+1
        else pos=pos+1 end
    end
end
return M
